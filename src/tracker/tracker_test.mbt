///|
fn test_u8(v : Int32) -> Byte {
  v.to_byte()
}

///|
fn bytes_from_ints(values : Array[Int32]) -> Bytes {
  let arr : Array[Byte] = []
  for v in values {
    arr.push(test_u8(v))
  }
  Bytes::from_array(arr[:])
}

///|
fn benc_int(v : Int64) -> @bencode.BValue {
  @bencode.BValue::Int(v)
}

///|
fn benc_bytes(b : Bytes) -> @bencode.BValue {
  @bencode.BValue::Bytes(b)
}

///|
fn benc_key(key : String) -> Bytes {
  @utf8.encode(key[:])
}

///|
test "http announce url query construction" {
  let info_hash = bytes_from_ints([
    0, 1, 32, 127, 128, 255, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77,
    78,
  ])
  let peer_id = b"-MB2020-123456789012"
  let req = @tracker.AnnounceRequest::new(info_hash, peer_id, 6881, 1024L)
  let url = @tracker.build_http_announce_url("http://t.example/announce", req)
  assert_true(url.has_prefix("http://t.example/announce?info_hash="))
  assert_true(url.contains("info_hash=%00%01%20%7F%80%FFABCDEFGHIJKLMN"))
  assert_true(url.contains("peer_id=-MB2020-123456789012"))
  assert_true(
    url.contains("&port=6881&uploaded=0&downloaded=0&left=1024&compact=1"),
  )
  assert_true(!url.contains("event="))
  let started = {
    ..req,
    event: @tracker.AnnounceEvent::Started,
    num_want: 50,
    key: Some(0xAB),
    ip: Some("1.2.3.4"),
  }
  let url2 = @tracker.build_http_announce_url(
    "http://t.example/announce?pass=1", started,
  )
  assert_true(url2.contains("?pass=1&info_hash="))
  assert_true(url2.contains("&event=started&numwant=50&key=171&ip=1.2.3.4"))
}

///|
test "http announce response compact and dict peers" {
  let peer4a = bytes_from_ints([1, 2, 3, 4, 0x1A, 0xE1])
  let peer4b = bytes_from_ints([5, 6, 7, 8, 0xC8, 0xD5])
  let peer6 = bytes_from_ints([
    0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0x1A, 0xE1,
  ])
  let body = @bencode.encode(
    @bencode.BValue::Dict([
      (benc_key("interval"), benc_int(1800L)),
      (benc_key("min interval"), benc_int(900L)),
      (benc_key("complete"), benc_int(5L)),
      (benc_key("incomplete"), benc_int(7L)),
      (benc_key("tracker id"), benc_bytes(b"tid-1")),
      (benc_key("peers"), benc_bytes(peer4a + peer4b)),
      (benc_key("peers6"), benc_bytes(peer6)),
      (benc_key("warning message"), benc_bytes(b"be nice")),
    ]),
  )
  let resp = @tracker.parse_http_response(body)
  assert_eq(resp.interval, 1800)
  assert_eq(resp.min_interval, Some(900))
  assert_eq(resp.complete, 5)
  assert_eq(resp.incomplete, 7)
  assert_eq(resp.tracker_id, Some("tid-1"))
  assert_eq(resp.warning_message, Some("be nice"))
  assert_eq(resp.peers.length(), 3)
  assert_eq(resp.peers[0].to_string(), "1.2.3.4:6881")
  assert_eq(resp.peers[1].to_string(), "5.6.7.8:51413")
  assert_true(resp.peers[2].is_ipv6())
  // Non-compact dictionary peer list.
  let dict_body = @bencode.encode(
    @bencode.BValue::Dict([
      (benc_key("interval"), benc_int(60L)),
      (
        benc_key("peers"),
        @bencode.BValue::List([
          @bencode.BValue::Dict([
            (benc_key("ip"), benc_bytes(b"9.8.7.6")),
            (benc_key("port"), benc_int(6881L)),
          ]),
          @bencode.BValue::Dict([
            (benc_key("ip"), benc_bytes(b"2001:db8::2")),
            (benc_key("port"), benc_int(6882L)),
          ]),
        ]),
      ),
    ]),
  )
  let resp2 = @tracker.parse_http_response(dict_body)
  assert_eq(resp2.peers.length(), 2)
  assert_eq(resp2.peers[0].to_string(), "9.8.7.6:6881")
  assert_eq(
    resp2.peers[1].to_string(),
    "[2001:0db8:0000:0000:0000:0000:0000:0002]:6882",
  )
  // Failure reason raises a tracker error.
  let failure = @bencode.encode(
    @bencode.BValue::Dict([
      (benc_key("failure reason"), benc_bytes(b"torrent not registered")),
    ]),
  )
  let failed = try {
    ignore(@tracker.parse_http_response(failure))
    false
  } catch {
    @common.BtError::Tracker(msg) => msg == "torrent not registered"
    _ => false
  }
  assert_true(failed)
}

///|
test "udp tracker packets encode and parse" {
  let tx = 0x11223344
  let conn_req = @tracker.build_udp_connect_request(tx)
  assert_eq(conn_req.length(), 16)
  assert_eq(
    conn_req,
    bytes_from_ints([
      0x00, 0x00, 0x04, 0x17, 0x27, 0x10, 0x19, 0x80, 0, 0, 0, 0, 0x11, 0x22, 0x33,
      0x44,
    ]),
  )
  let conn_resp = bytes_from_ints([
    0, 0, 0, 0, 0x11, 0x22, 0x33, 0x44, 0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE,
    0xF0,
  ])
  let conn_id = @tracker.parse_udp_connect_response(conn_resp, tx)
  assert_eq(conn_id, 0x123456789ABCDEF0L)
  let info_hash = Bytes::make(20, test_u8(0xAA))
  let peer_id = Bytes::make(20, test_u8(0xBB))
  let req = {
    ..@tracker.AnnounceRequest::new(info_hash, peer_id, 6881, 42L),
    event: @tracker.AnnounceEvent::Started,
    num_want: 30,
  }
  let announce_req = @tracker.build_udp_announce_request(conn_id, req, tx)
  assert_eq(announce_req.length(), 98)
  assert_eq(@common.read_u32_be(announce_req, 8), Some(1L))
  assert_eq(@common.read_u32_be(announce_req, 12), Some(0x11223344L))
  assert_eq(@common.read_u32_be(announce_req, 80), Some(2L))
  assert_eq(@common.read_u32_be(announce_req, 92), Some(30L))
  assert_eq(@common.read_u16_be(announce_req, 96), Some(6881))
  let peer = bytes_from_ints([1, 2, 3, 4, 0x1A, 0xE1])
  let resp_packet = @bencode.BValue::List([])
  ignore(resp_packet)
  let announce_resp = bytes_from_ints([
      0, 0, 0, 1, 0x11, 0x22, 0x33, 0x44, 0, 0, 0x03, 0x84, 0, 0, 0, 3, 0, 0, 0,
      4,
    ]) +
    peer
  let resp = @tracker.parse_udp_announce_response(announce_resp, tx)
  assert_eq(resp.interval, 900)
  assert_eq(resp.complete, 4)
  assert_eq(resp.incomplete, 3)
  assert_eq(resp.peers.length(), 1)
  assert_eq(resp.peers[0].to_string(), "1.2.3.4:6881")
  // Error action.
  let err_packet = bytes_from_ints([0, 0, 0, 3, 0x11, 0x22, 0x33, 0x44]) +
    b"bad announce"
  let failed = try {
    ignore(@tracker.parse_udp_announce_response(err_packet, tx))
    false
  } catch {
    @common.BtError::Tracker(msg) => msg == "bad announce"
    _ => false
  }
  assert_true(failed)
}

///|
test "udp tracker url parsing" {
  assert_eq(
    @tracker.parse_udp_tracker_url("udp://tracker.example.com:6969/announce"),
    ("tracker.example.com", (6969).to_uint16()),
  )
  assert_eq(
    @tracker.parse_udp_tracker_url("udp://[2001:db8::1]:80"),
    ("2001:db8::1", (80).to_uint16()),
  )
  for
    bad in [
      "http://x:80", "udp://host", "udp://:80", "udp://host:0", "udp://host:70000",
    ] {
    let failed = try {
      ignore(@tracker.parse_udp_tracker_url(bad))
      false
    } catch {
      _ => true
    }
    assert_true(failed, msg="expected invalid tracker url: \{bad}")
  }
}
