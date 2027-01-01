///|
/// A decoded KRPC (DHT) message.
#derive(Eq, Debug)
pub(all) struct KrpcMessage {
  transaction_id : Bytes?
  kind : String
  query_method : String?
  args : @bencode.BValue?
  response : @bencode.BValue?
  error_code : Int64?
  error_message : String?
}

///|
fn b_key(key : String) -> Bytes {
  @utf8.encode(key[:])
}

///|
fn dict_lookup(
  dict : Array[(Bytes, @bencode.BValue)],
  key : String,
) -> @bencode.BValue? {
  @bencode.dict_get_str(dict, key)
}

///|
fn extract_dict(value : @bencode.BValue?) -> Array[(Bytes, @bencode.BValue)]? {
  match value {
    Some(@bencode.Dict(d)) => Some(d)
    _ => None
  }
}

///|
/// Parses a KRPC message from bencoded bytes.
pub fn KrpcMessage::parse(data : Bytes) -> KrpcMessage raise @common.BtError {
  let decoded = @bencode.decode(data) catch {
    @common.BtError::Bencode(m) =>
      raise @common.BtError::Dht("invalid KRPC bencode: \{m}")
    _ => raise @common.BtError::Dht("invalid KRPC bencode")
  }
  let dict = match decoded {
    @bencode.Dict(d) => d
    _ => raise @common.BtError::Dht("KRPC message must be a dictionary")
  }
  let transaction_id = @bencode.dict_get_bytes(dict, "t")
  if transaction_id is None {
    raise @common.BtError::Dht("KRPC message missing transaction id")
  }
  let kind = @bencode.dict_get_string(dict, "y")
  let y = match kind {
    Some(v) => v
    None => raise @common.BtError::Dht("KRPC message missing y field")
  }
  match y {
    "q" => {
      let query_method = @bencode.dict_get_string(dict, "q")
      if query_method is None {
        raise @common.BtError::Dht("KRPC query missing q field")
      }
      let args = dict_lookup(dict, "a")
      let args_dict = extract_dict(args)
      if args_dict is None {
        raise @common.BtError::Dht("KRPC query missing a dictionary")
      }
      {
        transaction_id,
        kind: y,
        query_method,
        args,
        response: None,
        error_code: None,
        error_message: None,
      }
    }
    "r" => {
      let response = dict_lookup(dict, "r")
      let response_dict = extract_dict(response)
      if response_dict is None {
        raise @common.BtError::Dht("KRPC response missing r dictionary")
      }
      {
        transaction_id,
        kind: y,
        query_method: None,
        args: None,
        response,
        error_code: None,
        error_message: None,
      }
    }
    "e" => {
      let list = match dict_lookup(dict, "e") {
        Some(@bencode.List(items)) => items
        _ => raise @common.BtError::Dht("KRPC error missing e list")
      }
      if list.length() < 2 {
        raise @common.BtError::Dht("KRPC error list must have two items")
      }
      let code = match list[0] {
        @bencode.Int(v) => v
        _ => raise @common.BtError::Dht("KRPC error code must be integer")
      }
      let message = match list[1] {
        @bencode.Bytes(b) => @utf8.decode_lossy(b[:])
        _ => raise @common.BtError::Dht("KRPC error message must be a string")
      }
      {
        transaction_id,
        kind: y,
        query_method: None,
        args: None,
        response: None,
        error_code: Some(code),
        error_message: Some(message),
      }
    }
    _ => raise @common.BtError::Dht("unknown KRPC message type: \{y}")
  }
}

///|
pub fn KrpcMessage::id(self : KrpcMessage) -> Bytes? {
  let container = match self.kind {
    "q" => self.args
    "r" => self.response
    _ => None
  }
  match container {
    Some(@bencode.Dict(d)) => @bencode.dict_get_bytes(d, "id")
    _ => None
  }
}

///|
fn container_dict(self : KrpcMessage) -> Array[(Bytes, @bencode.BValue)]? {
  let container = match self.kind {
    "q" => self.args
    "r" => self.response
    _ => None
  }
  match container {
    Some(@bencode.Dict(d)) => Some(d)
    _ => None
  }
}

///|
pub fn KrpcMessage::target(self : KrpcMessage) -> Bytes? {
  match container_dict(self) {
    Some(d) => @bencode.dict_get_bytes(d, "target")
    None => None
  }
}

///|
pub fn KrpcMessage::info_hash(self : KrpcMessage) -> Bytes? {
  match container_dict(self) {
    Some(d) => @bencode.dict_get_bytes(d, "info_hash")
    None => None
  }
}

///|
pub fn KrpcMessage::token(self : KrpcMessage) -> Bytes? {
  match container_dict(self) {
    Some(d) => @bencode.dict_get_bytes(d, "token")
    None => None
  }
}

///|
pub fn KrpcMessage::port(self : KrpcMessage) -> UInt16? {
  match container_dict(self) {
    Some(d) =>
      match @bencode.dict_get_int(d, "port") {
        Some(p) if p > 0L && p <= 65535L => Some(p.to_uint16())
        _ => None
      }
    None => None
  }
}

///|
pub fn KrpcMessage::implied_port(self : KrpcMessage) -> Bool {
  match container_dict(self) {
    Some(d) =>
      match @bencode.dict_get_int(d, "implied_port") {
        Some(v) if v != 0L => true
        _ => false
      }
    None => false
  }
}

///|
pub fn KrpcMessage::nodes(self : KrpcMessage) -> Array[DhtNode] {
  match container_dict(self) {
    Some(d) =>
      match @bencode.dict_get_bytes(d, "nodes") {
        Some(b) => parse_compact_nodes(b)
        None => []
      }
    None => []
  }
}

///|
pub fn KrpcMessage::values(self : KrpcMessage) -> Array[@common.PeerAddress] {
  let out : Array[@common.PeerAddress] = []
  let d = match container_dict(self) {
    Some(d) => d
    None => return out
  }
  match @bencode.dict_get_list(d, "values") {
    Some(items) => {
      for item in items {
        match item {
          @bencode.Bytes(b) =>
            if b.length() == 6 {
              for addr in @common.parse_compact_peers_v4(b) {
                out.push(addr)
              }
            }
          _ => ()
        }
      }
      out
    }
    None => out
  }
}

///|
/// Encodes a query message.
pub fn encode_query(
  transaction_id : Bytes,
  method_name : String,
  args : Array[(Bytes, @bencode.BValue)],
) -> Bytes {
  @bencode.encode(
    @bencode.BValue::Dict([
      (b_key("a"), @bencode.BValue::Dict(args)),
      (b_key("q"), @bencode.BValue::Bytes(@utf8.encode(method_name[:]))),
      (b_key("t"), @bencode.BValue::Bytes(transaction_id)),
      (b_key("y"), @bencode.BValue::Bytes(b"q")),
    ]),
  )
}

///|
/// Encodes a response message.
pub fn encode_response(
  transaction_id : Bytes,
  response : Array[(Bytes, @bencode.BValue)],
) -> Bytes {
  @bencode.encode(
    @bencode.BValue::Dict([
      (b_key("r"), @bencode.BValue::Dict(response)),
      (b_key("t"), @bencode.BValue::Bytes(transaction_id)),
      (b_key("y"), @bencode.BValue::Bytes(b"r")),
    ]),
  )
}

///|
/// Encodes a KRPC error message.
pub fn encode_error(
  transaction_id : Bytes,
  code : Int64,
  message : String,
) -> Bytes {
  @bencode.encode(
    @bencode.BValue::Dict([
      (
        b_key("e"),
        @bencode.BValue::List([
          @bencode.BValue::Int(code),
          @bencode.BValue::Bytes(@utf8.encode(message[:])),
        ]),
      ),
      (b_key("t"), @bencode.BValue::Bytes(transaction_id)),
      (b_key("y"), @bencode.BValue::Bytes(b"e")),
    ]),
  )
}

///|
/// Encodes compact node info: 20-byte id + 4-byte IPv4 + 2-byte port.
pub fn encode_compact_nodes(nodes : Array[DhtNode]) -> Bytes {
  let arr : Array[Byte] = []
  for node in nodes {
    if node.id.length() != NODE_ID_LENGTH {
      continue
    }
    let colon = match node.addr.rev_find(":") {
      Some(i) => i
      None => continue
    }
    let host = node.addr[0:colon].to_owned()
    let ip = match @common.parse_ipv4(host) {
      Some(b) => b
      None => continue
    }
    let port_text = node.addr[colon + 1:node.addr.length()].to_owned()
    let mut port = 0
    let mut valid = port_text.length() > 0
    for ch in port_text {
      if ch < '0' || ch > '9' {
        valid = false
        break
      }
      port = port * 10 + (ch.to_int() - '0'.to_int())
    }
    if !valid || port <= 0 || port > 65535 {
      continue
    }
    for b in node.id {
      arr.push(b)
    }
    for b in ip {
      arr.push(b)
    }
    arr.push(((port >> 8) & 0xFF).to_byte())
    arr.push((port & 0xFF).to_byte())
  }
  Bytes::from_array(arr[:])
}

///|
/// Parses compact node info into DHT nodes (IPv4 only).
pub fn parse_compact_nodes(data : Bytes) -> Array[DhtNode] {
  let nodes : Array[DhtNode] = []
  let count = data.length() / 26
  for i in 0..<count {
    let base = i * 26
    let id = data[base:base + 20].to_owned()
    let ip = data[base + 20:base + 24].to_owned()
    let port = ((data[base + 24].to_int() << 8) | data[base + 25].to_int()).to_uint16()
    let addr = @common.PeerAddress::V4(ip, port).to_string()
    nodes.push({ id, addr, last_seen: 0L, failures: 0, })
  }
  nodes
}

///|
pub fn encode_ping_query(transaction_id : Bytes, id : Bytes) -> Bytes {
  encode_query(transaction_id, "ping", [
    (b_key("id"), @bencode.BValue::Bytes(id)),
  ])
}

///|
pub fn encode_find_node_query(
  transaction_id : Bytes,
  id : Bytes,
  target : Bytes,
) -> Bytes {
  encode_query(transaction_id, "find_node", [
    (b_key("id"), @bencode.BValue::Bytes(id)),
    (b_key("target"), @bencode.BValue::Bytes(target)),
  ])
}

///|
pub fn encode_get_peers_query(
  transaction_id : Bytes,
  id : Bytes,
  info_hash : Bytes,
) -> Bytes {
  encode_query(transaction_id, "get_peers", [
    (b_key("id"), @bencode.BValue::Bytes(id)),
    (b_key("info_hash"), @bencode.BValue::Bytes(info_hash)),
  ])
}

///|
pub fn encode_announce_peer_query(
  transaction_id : Bytes,
  id : Bytes,
  info_hash : Bytes,
  port : UInt16,
  token : Bytes,
  implied_port : Bool,
) -> Bytes {
  let args : Array[(Bytes, @bencode.BValue)] = [
    (b_key("id"), @bencode.BValue::Bytes(id)),
    (b_key("info_hash"), @bencode.BValue::Bytes(info_hash)),
    (b_key("port"), @bencode.BValue::Int(port.to_int64())),
    (b_key("token"), @bencode.BValue::Bytes(token)),
  ]
  if implied_port {
    args.push((b_key("implied_port"), @bencode.BValue::Int(1L)))
  }
  encode_query(transaction_id, "announce_peer", args)
}

///|
pub fn encode_ping_response(transaction_id : Bytes, id : Bytes) -> Bytes {
  encode_response(transaction_id, [(b_key("id"), @bencode.BValue::Bytes(id))])
}

///|
pub fn encode_find_node_response(
  transaction_id : Bytes,
  id : Bytes,
  nodes : Array[DhtNode],
) -> Bytes {
  encode_response(transaction_id, [
    (b_key("id"), @bencode.BValue::Bytes(id)),
    (b_key("nodes"), @bencode.BValue::Bytes(encode_compact_nodes(nodes))),
  ])
}

///|
pub fn encode_get_peers_response_peers(
  transaction_id : Bytes,
  id : Bytes,
  token : Bytes,
  peers : Array[Bytes],
) -> Bytes {
  let values : Array[@bencode.BValue] = []
  for peer in peers {
    values.push(@bencode.BValue::Bytes(peer))
  }
  encode_response(transaction_id, [
    (b_key("id"), @bencode.BValue::Bytes(id)),
    (b_key("token"), @bencode.BValue::Bytes(token)),
    (b_key("values"), @bencode.BValue::List(values)),
  ])
}

///|
pub fn encode_get_peers_response_nodes(
  transaction_id : Bytes,
  id : Bytes,
  token : Bytes,
  nodes : Array[DhtNode],
) -> Bytes {
  encode_response(transaction_id, [
    (b_key("id"), @bencode.BValue::Bytes(id)),
    (b_key("nodes"), @bencode.BValue::Bytes(encode_compact_nodes(nodes))),
    (b_key("token"), @bencode.BValue::Bytes(token)),
  ])
}

///|
pub fn encode_announce_peer_response(
  transaction_id : Bytes,
  id : Bytes,
) -> Bytes {
  encode_response(transaction_id, [(b_key("id"), @bencode.BValue::Bytes(id))])
}
