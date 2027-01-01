///|
fn net_test_bytes(n : Int32, fill : Int32) -> Bytes {
  let arr : Array[Byte] = []
  for i in 0..<n {
    arr.push((fill + i).to_byte())
  }
  Bytes::from_array(arr[:])
}

///|
async test "dht server and client full query cycle" {
  @async.with_task_group() <| group => {
    let server = @dht.DhtServer::bind((0).to_uint16()) catch {
      e => {
        assert_true(false, msg="bind failed: \{e.message()}")
        panic()
      }
    }
    let addr = server.local_addr()
    group.spawn_bg(no_wait=true) <| () => { server.run() catch { _ => () } }
    let cfg = @dht.DhtConfig::new([addr], (6881).to_uint16())
    let client = @dht.DhtClient::new(cfg)
    assert_true(client.ping(addr))
    assert_true(client.bootstrap() >= 1)
    let info_hash = net_test_bytes(20, 1)
    let (peers, nodes, token) = client.get_peers_from(addr, info_hash)
    assert_true(peers.is_empty())
    ignore(nodes)
    let token = token.unwrap()
    assert_eq(token.length(), 8)
    assert_true(
      client.announce_peer(addr, token, info_hash, (7777).to_uint16()),
    )
    let (peers_after, _, _) = client.get_peers_from(addr, info_hash)
    assert_eq(peers_after.length(), 1)
    assert_eq(peers_after[0].port(), (7777).to_uint16())
    // high-level lookup through bootstrap list finds the announced peer.
    let result = client.get_peers(info_hash)
    assert_true(result.peers.length() >= 1)
  }
}
