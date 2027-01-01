///|
fn peer_id_bytes(text : String) -> Bytes {
  let raw = @utf8.encode(text[:])
  let arr = FixedArray::make(20, 'x'.to_int().to_byte())
  for i in 0..<raw.length() {
    if i < 20 {
      arr[i] = raw[i]
    }
  }
  Bytes::from_array(arr[:])
}

///|
fn root32(text : String) -> Bytes {
  let raw = @utf8.encode(text[:])
  let arr = FixedArray::make(32, 'x'.to_int().to_byte())
  for i in 0..<raw.length() {
    if i < 32 {
      arr[i] = raw[i]
    }
  }
  Bytes::from_array(arr[:])
}

///|
test "peer handshake encode decode and reserved bits" {
  let info_hash = peer_id_bytes("info-hash")
  let peer_id = @peer.generate_peer_id()
  assert_eq(peer_id.length(), 20)
  assert_true(peer_id.has_prefix(b"-MB0001-"))
  let hs = @peer.Handshake::new(
    info_hash,
    peer_id,
    extended=true,
    dht=true,
    fast=true,
    v2=true,
  )
  let encoded = hs.encode()
  assert_eq(encoded.length(), 68)
  let decoded = @peer.Handshake::decode(encoded)
  assert_eq(decoded.info_hash, info_hash)
  assert_eq(decoded.peer_id, peer_id)
  assert_true(decoded.supports_extension())
  assert_true(decoded.supports_dht())
  assert_true(decoded.supports_fast())
  assert_true(decoded.supports_v2())
  let plain = @peer.Handshake::new(info_hash, peer_id)
  let plain_decoded = @peer.Handshake::decode(plain.encode())
  assert_true(!plain_decoded.supports_extension())
  assert_true(!plain_decoded.supports_dht())
  assert_true(!plain_decoded.supports_v2())
  let bad = try {
    ignore(@peer.Handshake::decode(b"short"))
    false
  } catch {
    _ => true
  }
  assert_true(bad)
}

///|
test "bitfield operations and validation" {
  let bf = @peer.Bitfield::new(10)
  assert_eq(bf.count(), 0)
  assert_true(!bf.has_all())
  bf.set(0)
  bf.set(7)
  bf.set(9)
  assert_true(bf.get(0))
  assert_true(bf.get(7))
  assert_true(bf.get(9))
  assert_true(!bf.get(8))
  assert_true(!bf.get(100))
  assert_eq(bf.count(), 3)
  let bytes = bf.to_bytes()
  assert_eq(bytes.length(), 2)
  assert_eq(bytes[0].to_int(), 0x81)
  assert_eq(bytes[1].to_int(), 0x40)
  let parsed = @peer.Bitfield::from_bytes(bytes, 10)
  assert_eq(parsed.count(), 3)
  // Spare bits set must be rejected.
  let failed = try {
    ignore(@peer.Bitfield::from_bytes(b"\xff\xff", 10))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  let full = @peer.Bitfield::new(8)
  for i in 0..<8 {
    full.set(i)
  }
  assert_true(full.has_all())
}

///|
test "peer messages encode decode roundtrip" {
  let block = b"0123456789abcdef"
  let messages : Array[@peer.PeerMessage] = [
    @peer.PeerMessage::KeepAlive,
    @peer.PeerMessage::Choke,
    @peer.PeerMessage::Unchoke,
    @peer.PeerMessage::Interested,
    @peer.PeerMessage::NotInterested,
    @peer.PeerMessage::Have(42),
    @peer.PeerMessage::Bitfield(b"\xFF\x80"),
    @peer.PeerMessage::Request(1, 16384, 16384),
    @peer.PeerMessage::Piece(1, 16384, block),
    @peer.PeerMessage::Cancel(1, 16384, 16384),
    @peer.PeerMessage::Port((6881).to_uint16()),
    @peer.PeerMessage::Reject(2, 0, 16384),
    @peer.PeerMessage::Extended((1).to_int().to_byte(), b"payload"),
    @peer.PeerMessage::HashRequest(root32("root"), 0, 2, 4, 5),
    @peer.PeerMessage::Hashes(root32("root"), 1, 4, 2, 3, b"hashhash"),
    @peer.PeerMessage::HashReject(root32("root"), 0, 2, 4, 1),
  ]
  for msg in messages {
    let encoded = msg.encode()
    assert_eq(@peer.frame_length(encoded), Some(encoded.length()))
    let (decoded, consumed) = @peer.PeerMessage::decode(encoded)
    assert_eq(consumed, encoded.length())
    assert_eq(decoded, msg)
  }
  assert_eq(@peer.frame_length(b"\x00\x00"), None)
  // Unknown message id and truncated frames raise.
  let unknown = b"\x00\x00\x00\x02\x63\x00"
  let failed = try {
    ignore(@peer.PeerMessage::decode(unknown))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  let truncated = try {
    ignore(@peer.PeerMessage::decode(b"\x00\x00\x00\x05\x04"))
    false
  } catch {
    _ => true
  }
  assert_true(truncated)
}

///|
test "extended handshake and ut_metadata messages" {
  let payload = @peer.encode_extended_handshake(
    metadata_size=100,
    port=(6881).to_uint16(),
  )
  let hs = @peer.parse_extended_handshake(payload)
  assert_eq(hs.ut_metadata_id(), Some((1).to_int().to_byte()))
  assert_eq(hs.metadata_size, Some(100))
  assert_eq(hs.port, Some((6881).to_uint16()))
  assert_eq(hs.reqq, Some(250))
  let request = @peer.encode_metadata_message(@peer.MetadataMessage::Request(2))
  assert_eq(
    @peer.parse_metadata_message(request),
    @peer.MetadataMessage::Request(2),
  )
  let reject = @peer.encode_metadata_message(@peer.MetadataMessage::Reject(3))
  assert_eq(
    @peer.parse_metadata_message(reject),
    @peer.MetadataMessage::Reject(3),
  )
  let data = b"binary\x00raw-bytes"
  let data_msg = @peer.encode_metadata_message(
    @peer.MetadataMessage::Data(1, 1000, data),
  )
  assert_eq(
    @peer.parse_metadata_message(data_msg),
    @peer.MetadataMessage::Data(1, 1000, data),
  )
}

///|
test "peer address parsing" {
  assert_eq(
    @peer.parse_peer_addr("1.2.3.4:6881"),
    ("1.2.3.4", (6881).to_uint16()),
  )
  assert_eq(@peer.parse_peer_addr("[::1]:6882"), ("::1", (6882).to_uint16()))
  let bad = try {
    ignore(@peer.parse_peer_addr("no-port"))
    false
  } catch {
    _ => true
  }
  assert_true(bad)
}
