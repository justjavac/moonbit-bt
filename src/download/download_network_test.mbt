///|
struct MockSeedConfig {
  info_hash : Bytes
  piece_data : Bytes
  piece_length : Int32
  piece_count : Int32
  metadata : Bytes?
  layer_hashes : Array[Bytes]
}

///|
async fn mock_seed_handle_conn(
  conn : @socket.Tcp,
  cfg : MockSeedConfig,
) -> Unit {
  let hs_bytes = conn.read_exactly(68)
  let hs = @peer.Handshake::decode(hs_bytes)
  if !hs.info_hash.equal(cfg.info_hash) {
    return
  }
  let server_hs = @peer.Handshake::new(
    hs.info_hash,
    @peer.generate_peer_id(),
    extended=true,
    dht=true,
    v2=true,
  )
  conn.write(server_hs.encode()[:])
  match cfg.metadata {
    Some(md) => {
      let payload = @peer.encode_extended_handshake(
        metadata_size=md.length(),
        port=(6881).to_uint16(),
      )
      let msg : @peer.PeerMessage = @peer.PeerMessage::Extended(
        (0).to_int().to_byte(),
        payload,
      )
      conn.write(msg.encode()[:])
    }
    None => ()
  }
  let bf = @peer.Bitfield::new(cfg.piece_count)
  for i in 0..<cfg.piece_count {
    bf.set(i)
  }
  let bitfield_msg : @peer.PeerMessage = @peer.PeerMessage::Bitfield(
    bf.to_bytes(),
  )
  conn.write(bitfield_msg.encode()[:])
  for ;; {
    let len_bytes = conn.read_exactly(4)
    let length = match @common.read_u32_be(len_bytes, 0) {
      Some(v) => v.to_int()
      None => break
    }
    if length == 0 {
      continue
    }
    let body = conn.read_exactly(length)
    let frame : Array[Byte] = []
    for b in len_bytes {
      frame.push(b)
    }
    for b in body {
      frame.push(b)
    }
    let (msg, _) = @peer.PeerMessage::decode(Bytes::from_array(frame[:]))
    match msg {
      @peer.PeerMessage::Interested => {
        let reply : @peer.PeerMessage = @peer.PeerMessage::Unchoke
        conn.write(reply.encode()[:])
      }
      @peer.PeerMessage::Request(index, begin, req_len) => {
        let start = index.to_int64() * cfg.piece_length.to_int64() +
          begin.to_int64()
        let end = start + req_len.to_int64()
        if start >= 0L && end <= cfg.piece_data.length().to_int64() {
          let block = cfg.piece_data[start.to_int():end.to_int()].to_owned()
          let reply : @peer.PeerMessage = @peer.PeerMessage::Piece(
            index, begin, block,
          )
          conn.write(reply.encode()[:])
        }
      }
      @peer.PeerMessage::Extended(ext_id, payload) =>
        match cfg.metadata {
          Some(md) if ext_id.to_int() != 0 =>
            match @peer.parse_metadata_message(payload) {
              @peer.MetadataMessage::Request(piece) => {
                let offset = piece * @peer.METADATA_PIECE_SIZE
                if offset >= 0 && offset < md.length() {
                  let end = if offset + @peer.METADATA_PIECE_SIZE < md.length() {
                    offset + @peer.METADATA_PIECE_SIZE
                  } else {
                    md.length()
                  }
                  let data = md[offset:end].to_owned()
                  let reply_payload = @peer.encode_metadata_message(
                    @peer.MetadataMessage::Data(piece, md.length(), data),
                  )
                  let reply : @peer.PeerMessage = @peer.PeerMessage::Extended(
                    ext_id, reply_payload,
                  )
                  conn.write(reply.encode()[:])
                }
              }
              _ => ()
            }
          _ => ()
        }
      @peer.PeerMessage::HashRequest(root, base, index, length, proof) => {
        let hashes_bytes = FixedArray::make(length * 32, b"\x00"[0])
        for k in 0..<length {
          let h = if index + k < cfg.layer_hashes.length() {
            cfg.layer_hashes[index + k]
          } else {
            @metainfo.zero_hash_32()
          }
          for j in 0..<32 {
            hashes_bytes[k * 32 + j] = h[j]
          }
        }
        let reply : @peer.PeerMessage = @peer.PeerMessage::Hashes(
          root,
          base,
          index,
          length,
          proof,
          Bytes::from_array(hashes_bytes[:]),
        )
        conn.write(reply.encode()[:])
      }
      _ => ()
    }
  }
}

///|
async fn mock_seed_run(
  server : @socket.TcpServer,
  cfg : MockSeedConfig,
) -> Unit {
  for ;; {
    let conn = server.accept()
    mock_seed_handle_conn(conn, cfg) catch {
      _ => ()
    }
    conn.close()
  }
}

///|
fn sample_data(n : Int32) -> Bytes {
  let arr : Array[Byte] = []
  for i in 0..<n {
    arr.push(((i * 37 + 11) % 256).to_byte())
  }
  Bytes::from_array(arr[:])
}

///|
fn dl_benc(key : String, value : @bencode.BValue) -> (Bytes, @bencode.BValue) {
  (@utf8.encode(key[:]), value)
}

///|
fn build_v1_torrent(data : Bytes, piece_length : Int32) -> (Bytes, Int32) {
  let pieces : Array[Byte] = []
  let n = data.length()
  let mut off = 0
  let mut count = 0
  while off < n {
    let end = if off + piece_length < n { off + piece_length } else { n }
    let h = @sha1.sum(data[off:end])
    for b in h {
      pieces.push(b)
    }
    off = end
    count += 1
  }
  let info = @bencode.BValue::Dict([
    dl_benc("length", @bencode.BValue::Int(n.to_int64())),
    dl_benc("name", @bencode.BValue::Bytes(b"test.bin")),
    dl_benc("piece length", @bencode.BValue::Int(piece_length.to_int64())),
    dl_benc("pieces", @bencode.BValue::Bytes(Bytes::from_array(pieces[:]))),
  ])
  let top = @bencode.BValue::Dict([
    dl_benc("announce", @bencode.BValue::Bytes(b"http://127.0.0.1:1/announce")),
    dl_benc("info", info),
  ])
  (@bencode.encode(top), count)
}

///|
fn build_v2_torrent(
  data : Bytes,
  piece_length : Int32,
  include_layers : Bool,
) -> (Bytes, Bytes, Array[Bytes], Int32) {
  let root = @metainfo.merkle_root_from_data(data).unwrap()
  let n = data.length()
  let hashes : Array[Bytes] = []
  let layer_bytes : Array[Byte] = []
  let mut off = 0
  while off < n {
    let end = if off + piece_length < n { off + piece_length } else { n }
    let h = @metainfo.merkle_piece_hash(data[off:end].to_owned(), piece_length).unwrap()
    hashes.push(h)
    for b in h {
      layer_bytes.push(b)
    }
    off = end
  }
  let info = @bencode.BValue::Dict([
    dl_benc(
      "file tree",
      @bencode.BValue::Dict([
        dl_benc(
          "test.bin",
          @bencode.BValue::Dict([
            dl_benc(
              "",
              @bencode.BValue::Dict([
                dl_benc("length", @bencode.BValue::Int(n.to_int64())),
                dl_benc("pieces root", @bencode.BValue::Bytes(root)),
              ]),
            ),
          ]),
        ),
      ]),
    ),
    dl_benc("meta version", @bencode.BValue::Int(2L)),
    dl_benc("name", @bencode.BValue::Bytes(b"test.bin")),
    dl_benc("piece length", @bencode.BValue::Int(piece_length.to_int64())),
  ])
  let entries : Array[(Bytes, @bencode.BValue)] = [dl_benc("info", info)]
  if include_layers {
    entries.push(
      dl_benc(
        "piece layers",
        @bencode.BValue::Dict([
          (root, @bencode.BValue::Bytes(Bytes::from_array(layer_bytes[:]))),
        ]),
      ),
    )
  }
  let top = @bencode.BValue::Dict(entries)
  (@bencode.encode(top), root, hashes, (layer_bytes.length() / 32).to_int())
}

///|
async test "download v1 torrent from local seed" {
  let data = sample_data(40000)
  let piece_length = 16384
  let (torrent_bytes, piece_count) = build_v1_torrent(data, piece_length)
  let torrent = @metainfo.Torrent::parse(torrent_bytes) catch { _ => panic() }
  let info_hash = torrent.handshake_info_hash().unwrap()
  let out_dir = "_build/dl_test_v1"
  @async.with_task_group() <| group => {
    let listen = @socket.Addr::parse("127.0.0.1:0") catch { _ => panic() }
    let server = @socket.TcpServer(listen)
    let addr = server.local_addr().to_string()
    let cfg : MockSeedConfig = {
      info_hash,
      piece_data: data,
      piece_length,
      piece_count,
      metadata: None,
      layer_hashes: [],
    }
    group.spawn_bg(no_wait=true) <| () => {
      mock_seed_run(server, cfg) catch {
        _ => ()
      }
    }
    let config = { ..@download.DownloadConfig::new(out_dir), timeout_ms: 5000, }
    let stats = @download.download(torrent, [addr], config) catch {
      _ => panic()
    }
    assert_true(stats.complete)
    assert_eq(stats.pieces_done, piece_count)
    assert_eq(stats.downloaded_bytes, data.length().to_int64())
    let written = @fs.read_binary((out_dir + "/test.bin")[:]) catch {
      _ => panic()
    }
    assert_eq(written, data)
  }
}

///|
async test "download v2-only torrent from local seed" {
  let data = sample_data(20000)
  let piece_length = 16384
  let (torrent_bytes, _root, _hashes, piece_count) = build_v2_torrent(
    data, piece_length, true,
  )
  let torrent = @metainfo.Torrent::parse(torrent_bytes) catch { _ => panic() }
  assert_true(torrent.is_v2_only())
  let info_hash = torrent.handshake_info_hash().unwrap()
  let out_dir = "_build/dl_test_v2"
  @async.with_task_group() <| group => {
    let listen = @socket.Addr::parse("127.0.0.1:0") catch { _ => panic() }
    let server = @socket.TcpServer(listen)
    let addr = server.local_addr().to_string()
    let cfg : MockSeedConfig = {
      info_hash,
      piece_data: data,
      piece_length,
      piece_count,
      metadata: None,
      layer_hashes: [],
    }
    group.spawn_bg(no_wait=true) <| () => {
      mock_seed_run(server, cfg) catch {
        _ => ()
      }
    }
    let config = { ..@download.DownloadConfig::new(out_dir), timeout_ms: 5000, }
    let stats = @download.download(torrent, [addr], config) catch {
      _ => panic()
    }
    assert_true(stats.complete)
    assert_eq(stats.pieces_done, piece_count)
    let written = @fs.read_binary((out_dir + "/test.bin")[:]) catch {
      _ => panic()
    }
    assert_eq(written, data)
  }
}

///|
async test "download v2-only magnet fetches metadata and piece layers" {
  let data = sample_data(40000)
  let piece_length = 16384
  let (torrent_bytes, root, hashes, piece_count) = build_v2_torrent(
    data, piece_length, true,
  )
  let parsed = @metainfo.Torrent::parse(torrent_bytes) catch { _ => panic() }
  let info_hash = parsed.handshake_info_hash().unwrap()
  let v2_hash = parsed.info_hash_v2.unwrap()
  let metadata = parsed.raw_info
  let out_dir = "_build/dl_test_magnet"
  @async.with_task_group() <| group => {
    let listen = @socket.Addr::parse("127.0.0.1:0") catch { _ => panic() }
    let server = @socket.TcpServer(listen)
    let addr = server.local_addr().to_string()
    let cfg : MockSeedConfig = {
      info_hash,
      piece_data: data,
      piece_length,
      piece_count,
      metadata: Some(metadata),
      layer_hashes: hashes,
    }
    group.spawn_bg(no_wait=true) <| () => {
      mock_seed_run(server, cfg) catch {
        _ => ()
      }
    }
    let uri = "magnet:?xt=urn:btmh:1220" +
      @common.hex_encode(v2_hash) +
      "&x.pe=" +
      addr
    let config = { ..@download.DownloadConfig::new(out_dir), timeout_ms: 5000, }
    let stats = @download.download_magnet(uri, config) catch { _ => panic() }
    assert_true(stats.complete)
    assert_eq(stats.pieces_done, piece_count)
    let written = @fs.read_binary((out_dir + "/test.bin")[:]) catch {
      _ => panic()
    }
    assert_eq(written, data)
    assert_eq(root.length(), 32)
  }
}
