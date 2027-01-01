///|
async test "peer session handshake and ut_metadata fetch" {
  let info_hash = peer_id_bytes("info-hash")
  let metadata_bytes = FixedArray::make(20000, b"\x00"[0])
  for i in 0..<20000 {
    metadata_bytes[i] = ((i * 31 + 7) % 256).to_byte()
  }
  let metadata = Bytes::from_array(metadata_bytes[:])
  let peer_id = @peer.generate_peer_id()
  @async.with_task_group() <| group => {
    let listen = @socket.Addr::parse("127.0.0.1:0") catch { _ => panic() }
    let server = @socket.TcpServer(listen)
    let addr = server.local_addr().to_string()
    group.spawn_bg(no_wait=true) <| () => {
      server_handle_metadata(server, info_hash, metadata) catch {
        _ => ()
      }
    }
    let session = @peer.PeerSession::connect(
      addr,
      info_hash,
      peer_id,
      timeout_ms=5000,
    ) catch {
      e => {
        assert_true(false, msg="connect failed: \{e.message()}")
        panic()
      }
    }
    defer session.close()
    assert_true(session.remote_supports_extension())
    let fetched = session.fetch_metadata(timeout_ms=5000) catch {
      e => {
        assert_true(false, msg="metadata fetch failed: \{e.message()}")
        panic()
      }
    }
    assert_eq(fetched, metadata)
  }
}

///|
async fn server_handle_metadata(
  server : @socket.TcpServer,
  info_hash : Bytes,
  metadata : Bytes,
) -> Unit {
  let conn = server.accept()
  defer conn.close()
  let client_hs_bytes = conn.read_exactly(68)
  let client_hs = @peer.Handshake::decode(client_hs_bytes)
  if !client_hs.info_hash.equal(info_hash) {
    return
  }
  let server_hs = @peer.Handshake::new(
    client_hs.info_hash,
    @peer.generate_peer_id(),
    extended=true,
  )
  conn.write(server_hs.encode()[:])
  let ext_payload = @peer.encode_extended_handshake(
    metadata_size=metadata.length(),
    port=(6881).to_uint16(),
  )
  let ext_msg : @peer.PeerMessage = @peer.PeerMessage::Extended(
    (0).to_int().to_byte(),
    ext_payload,
  )
  conn.write(ext_msg.encode()[:])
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
      @peer.PeerMessage::Extended(ext_id, payload) if ext_id.to_int() != 0 =>
        match @peer.parse_metadata_message(payload) {
          @peer.MetadataMessage::Request(piece) => {
            let offset = piece * @peer.METADATA_PIECE_SIZE
            let end = if offset + @peer.METADATA_PIECE_SIZE < metadata.length() {
              offset + @peer.METADATA_PIECE_SIZE
            } else {
              metadata.length()
            }
            if offset >= 0 && offset < metadata.length() {
              let data = metadata[offset:end].to_owned()
              let reply = @peer.encode_metadata_message(
                @peer.MetadataMessage::Data(piece, metadata.length(), data),
              )
              let msg = @peer.PeerMessage::Extended(
                (1).to_int().to_byte(),
                reply,
              )
              conn.write(msg.encode()[:])
            }
          }
          _ => ()
        }
      _ => ()
    }
  }
}
