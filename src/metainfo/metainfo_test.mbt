///|
fn test_byte(v : Int32) -> Byte {
  v.to_byte()
}

///|
fn dict_entry(
  key : String,
  value : @bencode.BValue,
) -> (Bytes, @bencode.BValue) {
  @bencode.entry(key, value)
}

///|
test "parse v1 single file torrent and magnet roundtrip" {
  let piece_hash = Bytes::make(20, 'A'.to_int().to_byte())
  let info = @bencode.BValue::Dict([
    dict_entry("length", @bencode.BValue::Int(4L)),
    dict_entry("name", @bencode.BValue::Bytes(b"file")),
    dict_entry("piece length", @bencode.BValue::Int(4L)),
    dict_entry("pieces", @bencode.BValue::Bytes(piece_hash)),
  ])
  let info_bytes = @bencode.encode(info)
  let root = @bencode.BValue::Dict([
    dict_entry("announce", @bencode.BValue::Bytes(b"http://t.example/announce")),
    dict_entry(
      "announce-list",
      @bencode.BValue::List([
        @bencode.BValue::List([
          @bencode.BValue::Bytes(b"http://t.example/announce"),
          @bencode.BValue::Bytes(b"udp://t.example:80/announce"),
        ]),
      ]),
    ),
    dict_entry("comment", @bencode.BValue::Bytes(b"hello")),
    dict_entry("info", info),
    dict_entry("url-list", @bencode.BValue::Bytes(b"https://w.example/file")),
  ])
  let torrent = @metainfo.Torrent::parse(@bencode.encode(root))
  assert_eq(torrent.name, "file")
  assert_eq(torrent.piece_length, 4)
  assert_eq(torrent.piece_count, 1)
  assert_eq(torrent.total_length, 4L)
  assert_eq(torrent.files.length(), 1)
  assert_eq(torrent.files[0].path_string(), "file")
  assert_eq(torrent.tracker_urls(), [
    "http://t.example/announce", "udp://t.example:80/announce",
  ])
  assert_eq(torrent.web_seeds, ["https://w.example/file"])
  assert_eq(torrent.info_hash_v1.unwrap(), @sha1.sum(info_bytes[:]))
  assert_eq(torrent.info_hash_v2, None)
  assert_eq(torrent.expected_v1_piece_hash(0).unwrap(), piece_hash)
  assert_eq(torrent.piece_size(0), 4L)
  // Reconstruct info bytes from info hash path.
  let from_info = @metainfo.from_info_bytes(info_bytes)
  assert_eq(from_info.info_hash_v1.unwrap(), @sha1.sum(info_bytes[:]))
  // Magnet link with this hash.
  let hash_hex = @common.hex_encode(torrent.info_hash_v1.unwrap())
  let uri = "magnet:?xt=urn:btih:\{hash_hex}&dn=My%20File&tr=udp://t.example:80/announce&xl=4&ws=https://w.example/file"
  let magnet = @metainfo.Magnet::parse(uri)
  assert_eq(magnet.info_hash_v1.unwrap(), torrent.info_hash_v1.unwrap())
  assert_eq(magnet.display_name, Some("My File"))
  assert_eq(magnet.trackers, ["udp://t.example:80/announce"])
  assert_eq(magnet.web_seeds, ["https://w.example/file"])
  assert_eq(magnet.exact_length, Some(4L))
  let roundtrip = @metainfo.Magnet::parse(magnet.to_uri())
  assert_eq(roundtrip, magnet)
  // Base32 btih form.
  let b32 = @base32.encode(torrent.info_hash_v1.unwrap()[:], padding=false)
  let magnet_b32 = @metainfo.Magnet::parse("magnet:?xt=urn:btih:\{b32}")
  assert_eq(magnet_b32.info_hash_v1.unwrap(), torrent.info_hash_v1.unwrap())
}

///|
test "parse v2-only torrent with piece layers" {
  let data = Bytes::make(20000, test_byte(7))
  let root_hash = @metainfo.merkle_root_from_data(data).unwrap()
  let p0 = @sha256.sum256(data[0:16384][:])
  let p1 = @sha256.sum256(data[16384:20000][:])
  let layers = p0 + p1
  let info = @bencode.BValue::Dict([
    dict_entry(
      "file tree",
      @bencode.BValue::Dict([
        dict_entry(
          "file.bin",
          @bencode.BValue::Dict([
            dict_entry(
              "",
              @bencode.BValue::Dict([
                dict_entry("length", @bencode.BValue::Int(20000L)),
                dict_entry("pieces root", @bencode.BValue::Bytes(root_hash)),
              ]),
            ),
          ]),
        ),
      ]),
    ),
    dict_entry("meta version", @bencode.BValue::Int(2L)),
    dict_entry("name", @bencode.BValue::Bytes(b"v2file")),
    dict_entry("piece length", @bencode.BValue::Int(16384L)),
  ])
  let info_bytes = @bencode.encode(info)
  let top = @bencode.BValue::Dict([
    dict_entry("info", info),
    dict_entry(
      "piece layers",
      @bencode.BValue::Dict([dict_entry_bytes(root_hash, layers)]),
    ),
  ])
  let torrent = @metainfo.Torrent::parse(@bencode.encode(top))
  assert_true(torrent.is_v2_only())
  assert_eq(torrent.info_hash_v1, None)
  assert_eq(torrent.info_hash_v2.unwrap(), @sha256.sum256(info_bytes[:]))
  assert_eq(torrent.piece_count, 2)
  assert_eq(torrent.total_length, 20000L)
  assert_eq(torrent.piece_size(0), 16384L)
  assert_eq(torrent.piece_size(1), 3616L)
  assert_eq(torrent.expected_v2_piece_hash(0).unwrap(), p0)
  assert_eq(torrent.expected_v2_piece_hash(1).unwrap(), p1)
  match torrent.v2_piece_location(1) {
    Some((idx, offset)) => {
      assert_eq(idx, 0)
      assert_eq(offset, 16384L)
    }
    None => panic()
  }
  assert_eq(torrent.handshake_info_hash().unwrap().length(), 20)
  // Corrupted piece layer must be rejected.
  let bad_layers = Bytes::make(64, test_byte(0))
  let bad_top = @bencode.BValue::Dict([
    dict_entry("info", info),
    dict_entry(
      "piece layers",
      @bencode.BValue::Dict([dict_entry_bytes(root_hash, bad_layers)]),
    ),
  ])
  let failed = try {
    ignore(@metainfo.Torrent::parse(@bencode.encode(bad_top)))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
fn dict_entry_bytes(key : Bytes, value : Bytes) -> (Bytes, @bencode.BValue) {
  (key, @bencode.BValue::Bytes(value))
}

///|
test "v2 multi-file piece mapping and hybrid parsing" {
  let data_a = b"hello"
  let data_b = b"world!"
  let root_a = @metainfo.merkle_root_from_data(data_a).unwrap()
  let root_b = @metainfo.merkle_root_from_data(data_b).unwrap()
  let info = @bencode.BValue::Dict([
    dict_entry(
      "file tree",
      @bencode.BValue::Dict([
        dict_entry(
          "dir",
          @bencode.BValue::Dict([
            dict_entry(
              "a.txt",
              @bencode.BValue::Dict([
                dict_entry(
                  "",
                  @bencode.BValue::Dict([
                    dict_entry("length", @bencode.BValue::Int(5L)),
                    dict_entry("pieces root", @bencode.BValue::Bytes(root_a)),
                  ]),
                ),
              ]),
            ),
            dict_entry(
              "b.txt",
              @bencode.BValue::Dict([
                dict_entry(
                  "",
                  @bencode.BValue::Dict([
                    dict_entry("length", @bencode.BValue::Int(6L)),
                    dict_entry("pieces root", @bencode.BValue::Bytes(root_b)),
                  ]),
                ),
              ]),
            ),
          ]),
        ),
      ]),
    ),
    dict_entry("meta version", @bencode.BValue::Int(2L)),
    dict_entry("name", @bencode.BValue::Bytes(b"root")),
    dict_entry("piece length", @bencode.BValue::Int(16384L)),
  ])
  let top = @bencode.BValue::Dict([dict_entry("info", info)])
  let torrent = @metainfo.Torrent::parse(@bencode.encode(top))
  assert_eq(torrent.files.length(), 2)
  assert_eq(torrent.piece_count, 2)
  assert_eq(torrent.files[0].path_string(), "dir/a.txt")
  assert_eq(torrent.files[0].start_piece, 0)
  assert_eq(torrent.files[1].start_piece, 1)
  assert_eq(torrent.expected_v2_piece_hash(0).unwrap(), root_a)
  assert_eq(torrent.expected_v2_piece_hash(1).unwrap(), root_b)
  // btmh magnet parsing.
  let v2_hash = torrent.info_hash_v2.unwrap()
  let magnet = @metainfo.Magnet::parse(
    "magnet:?xt=urn:btmh:1220\{@common.hex_encode(v2_hash)}",
  )
  assert_eq(magnet.info_hash_v2.unwrap(), v2_hash)
  assert_eq(magnet.info_hash(), Some(v2_hash))
}

///|
test "magnet and torrent reject malformed inputs" {
  for
    bad in [
      "http://example.com", "magnet:?dn=name", "magnet:?xt=urn:btih:1234", "magnet:?xt=urn:btih:zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz",
      "magnet:?xt=urn:btmh:1220abcd",
    ] {
    let failed = try {
      ignore(@metainfo.Magnet::parse(bad))
      false
    } catch {
      _ => true
    }
    assert_true(failed, msg="expected invalid magnet: \{bad}")
  }
  // Path traversal in a v1 multi-file torrent.
  let info = @bencode.BValue::Dict([
    dict_entry(
      "files",
      @bencode.BValue::List([
        @bencode.BValue::Dict([
          dict_entry("length", @bencode.BValue::Int(1L)),
          dict_entry(
            "path",
            @bencode.BValue::List([
              @bencode.BValue::Bytes(b".."),
              @bencode.BValue::Bytes(b"evil"),
            ]),
          ),
        ]),
      ]),
    ),
    dict_entry("name", @bencode.BValue::Bytes(b"root")),
    dict_entry("piece length", @bencode.BValue::Int(16384L)),
    dict_entry("pieces", @bencode.BValue::Bytes(Bytes::make(20, test_byte(0)))),
  ])
  let top = @bencode.BValue::Dict([dict_entry("info", info)])
  let failed = try {
    ignore(@metainfo.Torrent::parse(@bencode.encode(top)))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}
