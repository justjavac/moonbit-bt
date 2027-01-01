///|
fn dht_id(text : String) -> Bytes {
  let arr = FixedArray::make(20, b"\x00"[0])
  let raw = @utf8.encode(text[:])
  for i in 0..<raw.length() {
    if i < 20 {
      arr[i] = raw[i]
    }
  }
  Bytes::from_array(arr[:])
}

///|
test "routing table buckets and closest nodes" {
  let local_id = dht_id("local_id")
  let table = @dht.RoutingTable::new(local_id)
  assert_eq(@dht.bucket_index(local_id, local_id), -1)
  let other = dht_id("other")
  assert_true(@dht.bucket_index(local_id, other) >= 0)
  assert_true(!table.insert(@dht.DhtNode::new(local_id, "127.0.0.1:1")))
  assert_true(!table.insert(@dht.DhtNode::new(b"short", "127.0.0.1:2")))
  let mut i = 0
  let mut accepted = 0
  while i < 30 {
    let id = dht_id("node-\{i}")
    if table.insert(@dht.DhtNode::new(id, "127.0.0.1:\{1000 + i}")) {
      accepted += 1
    }
    i += 1
  }
  assert_true(accepted > 0)
  assert_true(table.size() <= 160 * 8)
  let target = dht_id("node-5")
  let closest = table.closest(target, 4)
  assert_true(closest.length() <= 4)
  if closest.length() > 1 {
    assert_true(!@dht.xor_less(closest[1].id, closest[0].id, target))
  }
  // Failure tracking eventually evicts a node.
  let addr = closest[0].addr
  for _ in 0..<5 {
    table.mark_failure(addr)
  }
  let after = table.closest(target, 32)
  for node in after {
    assert_true(node.addr != addr)
  }
}

///|
test "krpc encode and parse" {
  let id = dht_id("self")
  let target = dht_id("target")
  let tx = b"aa"
  let ping = @dht.KrpcMessage::parse(@dht.encode_ping_query(tx, id))
  assert_eq(ping.kind, "q")
  assert_eq(ping.query_method, Some("ping"))
  assert_eq(ping.transaction_id, Some(tx))
  assert_eq(ping.id(), Some(id))
  let find = @dht.KrpcMessage::parse(
    @dht.encode_find_node_query(tx, id, target),
  )
  assert_eq(find.target(), Some(target))
  let get_peers = @dht.KrpcMessage::parse(
    @dht.encode_get_peers_query(tx, id, target),
  )
  assert_eq(get_peers.info_hash(), Some(target))
  let token = b"12345678"
  let announce = @dht.KrpcMessage::parse(
    @dht.encode_announce_peer_query(
      tx,
      id,
      target,
      (6881).to_uint16(),
      token,
      true,
    ),
  )
  assert_eq(announce.query_method, Some("announce_peer"))
  assert_eq(announce.port(), Some((6881).to_uint16()))
  assert_eq(announce.token(), Some(token))
  assert_true(announce.implied_port())
  // Compact nodes roundtrip.
  let nodes = [
    @dht.DhtNode::new(dht_id("node-a"), "1.2.3.4:6881"),
    @dht.DhtNode::new(dht_id("node-b"), "5.6.7.8:51413"),
  ]
  let compact = @dht.encode_compact_nodes(nodes)
  assert_eq(compact.length(), 52)
  let parsed = @dht.parse_compact_nodes(compact)
  assert_eq(parsed.length(), 2)
  assert_eq(parsed[0].id, nodes[0].id)
  assert_eq(parsed[0].addr, "1.2.3.4:6881")
  assert_eq(parsed[1].addr, "5.6.7.8:51413")
  let resp = @dht.KrpcMessage::parse(
    @dht.encode_find_node_response(tx, id, nodes),
  )
  assert_eq(resp.kind, "r")
  assert_eq(resp.id(), Some(id))
  assert_eq(resp.nodes().length(), 2)
  let peers_resp = @dht.KrpcMessage::parse(
    @dht.encode_get_peers_response_peers(tx, id, token, [
      b"\x01\x02\x03\x04\x1a\xe1",
    ]),
  )
  assert_eq(peers_resp.values().length(), 1)
  assert_eq(peers_resp.values()[0].to_string(), "1.2.3.4:6881")
  assert_eq(peers_resp.token(), Some(token))
  let err = @dht.KrpcMessage::parse(@dht.encode_error(tx, 203L, "bad token"))
  assert_eq(err.kind, "e")
  assert_eq(err.error_code, Some(203L))
  assert_eq(err.error_message, Some("bad token"))
  let malformed = try {
    ignore(@dht.KrpcMessage::parse(b"not-bencode"))
    false
  } catch {
    _ => true
  }
  assert_true(malformed)
}

///|
test "dht state handles ping find_node get_peers announce_peer" {
  let local_id = dht_id("server")
  let secret = dht_id("secret")
  let state = @dht.DhtState::new_with_secret(local_id, secret)
  let remote = dht_id("remote")
  let ping = @dht.encode_ping_query(b"p1", remote)
  let reply = state.handle_packet(ping, "127.0.0.1", (6881).to_uint16())
  assert_true(reply is Some(_))
  let pong = @dht.KrpcMessage::parse(reply.unwrap())
  assert_eq(pong.kind, "r")
  assert_eq(pong.id(), Some(local_id))
  assert_eq(state.table.size(), 1)
  // find_node returns compact nodes and inserts the querier.
  let target = dht_id("find-target")
  let find_reply = state.handle_packet(
    @dht.encode_find_node_query(b"p2", remote, target),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  assert_true(find_reply is Some(_))
  // get_peers without stored peers returns a token and nodes.
  let info_hash = dht_id("info-hash")
  let peers_reply = state.handle_packet(
    @dht.encode_get_peers_query(b"p3", remote, info_hash),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  let gp = @dht.KrpcMessage::parse(peers_reply.unwrap())
  let token = gp.token().unwrap()
  assert_eq(token.length(), 8)
  assert_true(gp.values().is_empty())
  // announce with a bad token gets error 203.
  let bad_reply = state.handle_packet(
    @dht.encode_announce_peer_query(
      b"p4",
      remote,
      info_hash,
      (7000).to_uint16(),
      b"badbadbad",
      false,
    ),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  let bad = @dht.KrpcMessage::parse(bad_reply.unwrap())
  assert_eq(bad.kind, "e")
  assert_eq(bad.error_code, Some(203L))
  // announce with valid token succeeds and stores peer.
  let ok_reply = state.handle_packet(
    @dht.encode_announce_peer_query(
      b"p5",
      remote,
      info_hash,
      (7000).to_uint16(),
      token,
      false,
    ),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  let ok = @dht.KrpcMessage::parse(ok_reply.unwrap())
  assert_eq(ok.kind, "r")
  let after = state.handle_packet(
    @dht.encode_get_peers_query(b"p6", remote, info_hash),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  let values = @dht.KrpcMessage::parse(after.unwrap()).values()
  assert_eq(values.length(), 1)
  assert_eq(values[0].to_string(), "127.0.0.1:7000")
  // implied_port uses the query source port.
  let info2 = dht_id("info-2")
  let reply2 = state.handle_packet(
    @dht.encode_get_peers_query(b"p7", remote, info2),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  let token2 = @dht.KrpcMessage::parse(reply2.unwrap()).token().unwrap()
  let implied = state.handle_packet(
    @dht.encode_announce_peer_query(
      b"p8",
      remote,
      info2,
      (1).to_uint16(),
      token2,
      true,
    ),
    "127.0.0.1",
    (4567).to_uint16(),
  )
  assert_eq(@dht.KrpcMessage::parse(implied.unwrap()).kind, "r")
  let values2 = state.handle_packet(
    @dht.encode_get_peers_query(b"p9", remote, info2),
    "127.0.0.1",
    (6881).to_uint16(),
  )
  assert_eq(
    @dht.KrpcMessage::parse(values2.unwrap()).values()[0].to_string(),
    "127.0.0.1:4567",
  )
  // Unknown method returns error 204.
  let unknown = @dht.encode_query(b"p10", "no_such_method", [
    (b"id", @bencode.BValue::Bytes(remote)),
  ])
  let unknown_reply = state.handle_packet(
    unknown,
    "127.0.0.1",
    (6881).to_uint16(),
  )
  assert_eq(
    @dht.KrpcMessage::parse(unknown_reply.unwrap()).error_code,
    Some(204L),
  )
}

///|
test "node address parsing" {
  assert_eq(
    @dht.parse_node_addr("tracker.example.com:6881"),
    ("tracker.example.com", (6881).to_uint16()),
  )
  assert_eq(
    @dht.parse_node_addr("[2001:db8::1]:6881"),
    ("2001:db8::1", (6881).to_uint16()),
  )
  let bad = try {
    ignore(@dht.parse_node_addr("nohostport"))
    false
  } catch {
    _ => true
  }
  assert_true(bad)
}
