///|
fn addr_from_parts(ip : String, port : UInt16) -> String {
  if ip.contains(":") {
    "[" + ip + "]:" + port.to_int().to_string()
  } else {
    ip + ":" + port.to_int().to_string()
  }
}

///|
/// In-memory DHT node state: routing table, token secret and announced peers.
/// Pure packet handling makes it usable both from the UDP server loop and tests.
pub(all) struct DhtState {
  local_id : Bytes
  table : RoutingTable
  token_secret : Bytes
  peers : Map[String, Array[@common.PeerAddress]]
}

///|
pub fn DhtState::new(local_id : Bytes) -> DhtState {
  {
    local_id,
    table: RoutingTable::new(local_id),
    token_secret: random_node_id(),
    peers: Map([]),
  }
}

///|
pub fn DhtState::new_with_secret(
  local_id : Bytes,
  token_secret : Bytes,
) -> DhtState {
  {
    local_id,
    table: RoutingTable::new(local_id),
    token_secret,
    peers: Map([]),
  }
}

///|
/// Generates the opaque announce token bound to a requester IP.
pub fn DhtState::token_for_ip(self : DhtState, ip : String) -> Bytes {
  let input = self.token_secret + @utf8.encode(ip[:])
  let digest = @sha1.sum(input[:])
  digest[0:8].to_owned()
}

///|
pub fn DhtState::verify_token(
  self : DhtState,
  ip : String,
  token : Bytes,
) -> Bool {
  let expected = self.token_for_ip(ip)
  if token.length() != expected.length() {
    return false
  }
  @common.bytes_equal(token[:], expected[:])
}

///|
fn error_for(message : KrpcMessage, code : Int64, text : String) -> Bytes {
  let tx = match message.transaction_id {
    Some(t) => t
    None => b""
  }
  encode_error(tx, code, text)
}

///|
/// Handles one raw KRPC packet and returns the response bytes if any.
/// Query packets always produce a response (possibly a KRPC error); response
/// and error packets update the routing table and produce no reply.
pub fn DhtState::handle_packet(
  self : DhtState,
  data : Bytes,
  from_ip : String,
  from_port : UInt16,
) -> Bytes? {
  let message = KrpcMessage::parse(data) catch { _ => return None }
  self.handle_message(message, from_ip, from_port)
}

///|
pub fn DhtState::handle_message(
  self : DhtState,
  message : KrpcMessage,
  from_ip : String,
  from_port : UInt16,
) -> Bytes? {
  let addr = addr_from_parts(from_ip, from_port)
  match message.kind {
    "r" => {
      match message.id() {
        Some(id) => ignore(self.table.insert(DhtNode::new(id, addr)))
        None => ()
      }
      None
    }
    "e" => None
    "q" => {
      let request_id = match message.id() {
        Some(id) if id.length() == NODE_ID_LENGTH => id
        _ => return Some(error_for(message, 203L, "Protocol Error: missing id"))
      }
      ignore(self.table.insert(DhtNode::new(request_id, addr)))
      let tx = match message.transaction_id {
        Some(t) => t
        None => b""
      }
      let method_name = match message.query_method {
        Some(m) => m
        None =>
          return Some(error_for(message, 203L, "Protocol Error: missing q"))
      }
      match method_name {
        "ping" => Some(encode_ping_response(tx, self.local_id))
        "find_node" => {
          let target = match message.target() {
            Some(t) if t.length() == NODE_ID_LENGTH => t
            _ =>
              return Some(
                error_for(message, 203L, "Protocol Error: bad target"),
              )
          }
          let nodes = self.table.closest(target, BUCKET_SIZE)
          Some(encode_find_node_response(tx, self.local_id, nodes))
        }
        "get_peers" => {
          let info_hash = match message.info_hash() {
            Some(h) if h.length() == NODE_ID_LENGTH => h
            _ =>
              return Some(
                error_for(message, 203L, "Protocol Error: bad info_hash"),
              )
          }
          let token = self.token_for_ip(from_ip)
          let key = @common.hex_encode(info_hash)
          match self.peers.get(key) {
            Some(list) if list.length() > 0 => {
              let compact : Array[Bytes] = []
              for peer in list {
                match peer.to_compact_v4() {
                  Some(b) => compact.push(b)
                  None => ()
                }
              }
              if compact.length() > 0 {
                Some(
                  encode_get_peers_response_peers(
                    tx,
                    self.local_id,
                    token,
                    compact,
                  ),
                )
              } else {
                let nodes = self.table.closest(info_hash, BUCKET_SIZE)
                Some(
                  encode_get_peers_response_nodes(
                    tx,
                    self.local_id,
                    token,
                    nodes,
                  ),
                )
              }
            }
            _ => {
              let nodes = self.table.closest(info_hash, BUCKET_SIZE)
              Some(
                encode_get_peers_response_nodes(tx, self.local_id, token, nodes),
              )
            }
          }
        }
        "announce_peer" => {
          let info_hash = match message.info_hash() {
            Some(h) if h.length() == NODE_ID_LENGTH => h
            _ =>
              return Some(
                error_for(message, 203L, "Protocol Error: bad info_hash"),
              )
          }
          let token = match message.token() {
            Some(t) => t
            None =>
              return Some(error_for(message, 203L, "Protocol Error: bad token"))
          }
          if !self.verify_token(from_ip, token) {
            return Some(error_for(message, 203L, "Protocol Error: bad token"))
          }
          let port = if message.implied_port() {
            from_port
          } else {
            match message.port() {
              Some(p) => p
              None =>
                return Some(
                  error_for(message, 203L, "Protocol Error: bad port"),
                )
            }
          }
          match @common.parse_ipv4(from_ip) {
            Some(ip_bytes) => {
              let key = @common.hex_encode(info_hash)
              let peer = @common.PeerAddress::V4(ip_bytes, port)
              match self.peers.get(key) {
                Some(list) => {
                  let mut exists = false
                  for existing in list {
                    if existing == peer {
                      exists = true
                    }
                  }
                  if !exists {
                    list.push(peer)
                  }
                }
                None => self.peers.set(key, [peer])
              }
            }
            None => ()
          }
          Some(encode_announce_peer_response(tx, self.local_id))
        }
        _ => Some(error_for(message, 204L, "Method Unknown"))
      }
    }
    _ => None
  }
}
