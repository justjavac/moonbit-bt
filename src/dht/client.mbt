///|
pub(all) struct DhtConfig {
  bootstrap : Array[String]
  node_id : Bytes?
  port : UInt16
  timeout_ms : Int32
}

///|
pub fn DhtConfig::new(bootstrap : Array[String], port : UInt16) -> DhtConfig {
  { bootstrap, node_id: None, port, timeout_ms: 4000, }
}

///|
pub(all) struct DhtLookupResult {
  closest : Array[DhtNode]
  peers : Array[@common.PeerAddress]
  tokens : Array[(String, Bytes)]
}

///|
pub(all) struct DhtClient {
  id : Bytes
  table : RoutingTable
  bootstrap : Array[String]
  port : UInt16
  timeout_ms : Int32
}

///|
/// Creates a DHT client with a fresh random node id.
pub fn DhtClient::new(config : DhtConfig) -> DhtClient {
  let id = match config.node_id {
    Some(id) if id.length() == NODE_ID_LENGTH => id
    _ => random_node_id()
  }
  {
    id,
    table: RoutingTable::new(id),
    bootstrap: config.bootstrap,
    port: config.port,
    timeout_ms: config.timeout_ms,
  }
}

///|
pub fn DhtClient::node_addr(self : DhtClient) -> String {
  "0.0.0.0:" + self.port.to_int().to_string()
}

///|
fn random_transaction_id() -> Bytes {
  let v = @random.uint32()
  let arr : Array[Byte] = [
    ((v >> 24) & 0xFFU).to_byte(),
    ((v >> 16) & 0xFFU).to_byte(),
    ((v >> 8) & 0xFFU).to_byte(),
    (v & 0xFFU).to_byte(),
  ]
  Bytes::from_array(arr[:])
}

///|
async fn exchange(
  addr : String,
  packet : Bytes,
  transaction_id : Bytes,
  timeout_ms : Int32,
) -> KrpcMessage? noraise {
  let (host, port) = parse_node_addr(addr) catch { _ => return None }
  let sock_addr = @socket.Addr::resolve(host[:], port~) catch {
    _ => return None
  }
  let client = @socket.UdpClient(sock_addr) catch { _ => return None }
  defer client.close()
  let response = @async.with_timeout(timeout_ms, () => {
    client.send(packet[:])
    client.recv()
  }) catch {
    _ => return None
  }
  let message = KrpcMessage::parse(response) catch { _ => return None }
  match message.transaction_id {
    Some(tx) if tx.equal(transaction_id) => Some(message)
    _ => None
  }
}

///|
fn DhtClient::absorb_response(
  self : DhtClient,
  addr : String,
  message : KrpcMessage,
) -> Unit {
  match message.id() {
    Some(id) if id.length() == NODE_ID_LENGTH =>
      ignore(self.table.insert(DhtNode::new(id, addr)))
    _ => ()
  }
  for node in message.nodes() {
    ignore(self.table.insert(node))
  }
}

///|
/// Sends a ping query. Returns true on a valid response.
pub async fn DhtClient::ping(self : DhtClient, addr : String) -> Bool noraise {
  let tx = random_transaction_id()
  let packet = encode_ping_query(tx, self.id)
  match exchange(addr, packet, tx, self.timeout_ms) {
    Some(message) if message.kind == "r" => {
      self.absorb_response(addr, message)
      true
    }
    _ => false
  }
}

///|
/// Sends find_node and returns discovered nodes, inserting them into the table.
pub async fn DhtClient::find_node(
  self : DhtClient,
  addr : String,
  target : Bytes,
) -> Array[DhtNode] noraise {
  let tx = random_transaction_id()
  let packet = encode_find_node_query(tx, self.id, target)
  match exchange(addr, packet, tx, self.timeout_ms) {
    Some(message) if message.kind == "r" => {
      let nodes = message.nodes()
      self.absorb_response(addr, message)
      nodes
    }
    _ => []
  }
}

///|
/// Sends one get_peers query to a specific node.
pub async fn DhtClient::get_peers_from(
  self : DhtClient,
  addr : String,
  info_hash : Bytes,
) -> (Array[@common.PeerAddress], Array[DhtNode], Bytes?) noraise {
  let tx = random_transaction_id()
  let packet = encode_get_peers_query(tx, self.id, info_hash)
  match exchange(addr, packet, tx, self.timeout_ms) {
    Some(message) if message.kind == "r" => {
      let values = message.values()
      let nodes = message.nodes()
      let token = message.token()
      self.absorb_response(addr, message)
      (values, nodes, token)
    }
    _ => ([], [], None)
  }
}

///|
/// Sends announce_peer to a node using a token previously received from it.
pub async fn DhtClient::announce_peer(
  self : DhtClient,
  addr : String,
  token : Bytes,
  info_hash : Bytes,
  port : UInt16,
  implied_port? : Bool,
) -> Bool noraise {
  let implied = match implied_port {
    Some(v) => v
    None => false
  }
  let tx = random_transaction_id()
  let packet = encode_announce_peer_query(
    tx,
    self.id,
    info_hash,
    port,
    token,
    implied,
  )
  match exchange(addr, packet, tx, self.timeout_ms) {
    Some(message) if message.kind == "r" => {
      self.absorb_response(addr, message)
      true
    }
    _ => false
  }
}

///|
/// Queries bootstrap nodes and one round of closest nodes, populating the
/// routing table.
pub async fn DhtClient::bootstrap(self : DhtClient) -> Int32 noraise {
  for addr in self.bootstrap.copy() {
    let nodes = self.find_node(addr, self.id)
    ignore(nodes)
  }
  let closest = self.table.closest(self.id, BUCKET_SIZE)
  for node in closest {
    ignore(self.find_node(node.addr, self.id))
  }
  self.table.size()
}

///|
/// Adds a node discovered by any means (e.g. from a torrent peer or cache).
pub fn DhtClient::add_node(
  self : DhtClient,
  id : Bytes,
  addr : String,
) -> Bool noraise {
  self.table.insert(DhtNode::new(id, addr))
}

///|
/// Merges a list of nodes into `candidates`, deduplicating by address.
fn merge_candidates(
  candidates : Array[DhtNode],
  nodes : Array[DhtNode],
) -> Unit {
  for node in nodes {
    let mut exists = false
    for existing in candidates {
      if existing.addr == node.addr {
        exists = true
      }
    }
    if !exists {
      candidates.push(node)
    }
  }
}

///|
/// Iterative Kademlia lookup. When `want_peers` is true, performs `get_peers`
/// queries and collects peers and announce tokens; otherwise performs
/// `find_node` queries.
pub async fn DhtClient::lookup(
  self : DhtClient,
  target : Bytes,
  want_peers : Bool,
) -> DhtLookupResult noraise {
  let candidates : Array[DhtNode] = []
  for node in self.table.closest(target, 64) {
    candidates.push(node)
  }
  // Query bootstrap nodes directly for the target to seed the candidate set.
  for addr in self.bootstrap.copy() {
    let tx = random_transaction_id()
    let packet = if want_peers {
      encode_get_peers_query(tx, self.id, target)
    } else {
      encode_find_node_query(tx, self.id, target)
    }
    match exchange(addr, packet, tx, self.timeout_ms) {
      Some(message) if message.kind == "r" => {
        self.absorb_response(addr, message)
        merge_candidates(candidates, message.nodes())
        if candidates.length() == 0 {
          // Seed with the bootstrap node itself when it did not return nodes.
          match message.id() {
            Some(id) => {
              let node = DhtNode::new(id, addr)
              ignore(self.table.insert(node))
              candidates.push(node)
            }
            _ => ()
          }
        }
      }
      _ => ()
    }
  }
  merge_candidates(candidates, self.table.closest(target, 64))
  let queried : Array[String] = []
  let peers : Array[@common.PeerAddress] = []
  let tokens : Array[(String, Bytes)] = []
  let token_addrs : Array[String] = []
  let mut rounds = 0
  while rounds < 6 {
    rounds += 1
    sort_nodes_by_distance(candidates, target)
    let selected : Array[DhtNode] = []
    for node in candidates {
      if selected.length() >= 8 {
        break
      }
      if !queried.contains(node.addr) {
        selected.push(node)
      }
    }
    if selected.length() == 0 {
      break
    }
    let mut discovered = 0
    for node in selected {
      queried.push(node.addr)
      let tx = random_transaction_id()
      let packet = if want_peers {
        encode_get_peers_query(tx, self.id, target)
      } else {
        encode_find_node_query(tx, self.id, target)
      }
      match exchange(node.addr, packet, tx, self.timeout_ms) {
        Some(message) if message.kind == "r" => {
          for peer in message.values() {
            let mut known = false
            for existing in peers {
              if existing == peer {
                known = true
              }
            }
            if !known {
              peers.push(peer)
            }
          }
          match message.token() {
            Some(token) =>
              if !token_addrs.contains(node.addr) {
                token_addrs.push(node.addr)
                tokens.push((node.addr, token))
              }
            None => ()
          }
          let new_nodes = message.nodes()
          let before = self.table.size()
          self.absorb_response(node.addr, message)
          discovered += self.table.size() - before
          merge_candidates(candidates, new_nodes)
        }
        _ => self.table.mark_failure(node.addr)
      }
    }
    if selected.length() > 0 && discovered == 0 && peers.length() > 0 {
      break
    }
  }
  let closest_nodes : Array[DhtNode] = []
  for node in candidates {
    closest_nodes.push(node)
  }
  sort_nodes_by_distance(closest_nodes, target)
  if closest_nodes.length() > BUCKET_SIZE {
    closest_nodes.truncate(BUCKET_SIZE)
  }
  { closest: closest_nodes, peers, tokens, }
}

///|
/// Looks up peers for a 20-byte info hash using the DHT.
pub async fn DhtClient::get_peers(
  self : DhtClient,
  info_hash : Bytes,
) -> DhtLookupResult noraise {
  if info_hash.length() != NODE_ID_LENGTH {
    return { closest: [], peers: [], tokens: [], }
  }
  self.lookup(info_hash, true)
}

///|
/// Announces this client's peer port for an info hash to nodes that returned
/// announce tokens during get_peers. Returns the number of successful announces.
pub async fn DhtClient::announce(
  self : DhtClient,
  info_hash : Bytes,
  port : UInt16,
) -> Int32 noraise {
  let result = self.get_peers(info_hash)
  let mut count = 0
  for entry in result.tokens {
    if self.announce_peer(entry.0, entry.1, info_hash, port) {
      count += 1
    }
  }
  count
}

///|
/// A running DHT UDP node that answers KRPC queries and maintains state.
pub(all) struct DhtServer {
  state : DhtState
  server : @socket.UdpServer
  addr : String
}

///|
/// Binds a DHT UDP server on `port` (0 picks an ephemeral port).
pub async fn DhtServer::bind(
  port : UInt16,
  node_id? : Bytes,
) -> DhtServer raise @common.BtError {
  let id = match node_id {
    Some(id) if id.length() == NODE_ID_LENGTH => id
    _ => random_node_id()
  }
  let listen = @socket.Addr::parse("0.0.0.0:" + port.to_int().to_string()) catch {
    e => raise @common.BtError::Network("invalid DHT listen address: \{e}")
  }
  let server = @socket.UdpServer(listen) catch {
    e => raise @common.BtError::Network("failed to bind DHT UDP socket: \{e}")
  }
  let bound = server.local_addr().to_string()
  let local_id = if bound.has_prefix("0.0.0.0:") {
    "127.0.0.1:" + bound[8:bound.length()].to_owned()
  } else {
    bound
  }
  { state: DhtState::new(id), server, addr: local_id, }
}

///|
pub fn DhtServer::local_addr(self : DhtServer) -> String {
  self.addr
}

///|
pub fn DhtServer::state(self : DhtServer) -> DhtState {
  self.state
}

///|
pub fn DhtServer::close(self : DhtServer) -> Unit {
  self.server.close()
}

///|
/// Processes incoming KRPC packets forever.
pub async fn DhtServer::run(self : DhtServer) -> Unit raise @common.BtError {
  for ;; {
    let (data, from) = self.server.recv() catch {
      e => raise @common.BtError::Network("DHT recv failed: \{e}")
    }
    let from_addr = from.to_string()
    let (from_ip, from_port) = parse_node_addr(from_addr) catch {
      _ => continue
    }
    match self.state.handle_packet(data, from_ip, from_port) {
      Some(reply) => self.server.send(reply[:], from) catch { _ => () }
      None => ()
    }
  }
}

///|
/// Binds and runs a DHT node (convenience wrapper around `DhtServer::bind`).
pub async fn serve_dht(
  port : UInt16,
  node_id? : Bytes,
) -> Unit raise @common.BtError {
  let server = DhtServer::bind(port, node_id?)
  defer server.close()
  server.run()
}
