///|
fn lossy(bytes : Bytes) -> String {
  @utf8.decode_lossy(bytes[:])
}

///|
fn value_opt_int(
  dict : Array[(Bytes, @bencode.BValue)],
  key : String,
) -> Int64? {
  @bencode.dict_get_int(dict, key)
}

///|
fn parse_peer_dicts(
  items : Array[@bencode.BValue],
) -> Array[@common.PeerAddress] raise @common.BtError {
  let peers : Array[@common.PeerAddress] = []
  for item in items {
    let dict = match item {
      @bencode.Dict(d) => d
      _ => raise @common.BtError::Tracker("peer entry must be a dictionary")
    }
    let ip = match @bencode.dict_get_str(dict, "ip") {
      Some(@bencode.Bytes(b)) => @utf8.decode_lossy(b[:])
      _ => raise @common.BtError::Tracker("peer entry missing ip")
    }
    let port = match value_opt_int(dict, "port") {
      Some(p) if p > 0L && p <= 65535L => p
      _ => raise @common.BtError::Tracker("peer entry missing valid port")
    }
    if ip.contains(":") {
      // IPv6 textual address.
      let addr = @common.PeerAddress::V6(parse_ipv6_text(ip), port.to_uint16())
      peers.push(addr)
    } else {
      match @common.parse_ipv4(ip) {
        Some(bytes) =>
          peers.push(@common.PeerAddress::V4(bytes, port.to_uint16()))
        None => raise @common.BtError::Tracker("invalid peer ip: \{ip}")
      }
    }
  }
  peers
}

///|
fn parse_ipv6_text(text : String) -> Bytes {
  // Minimal IPv6 literal parser used for non-compact dictionary responses.
  let zero = '\u0000'.to_int().to_byte()
  let bytes = FixedArray::make(16, zero)
  let parse_group = fn(part : StringView, out : Array[Int32]) -> Unit {
    for group in part.split(":") {
      if group.length() == 0 {
        continue
      }
      let mut value = 0
      for ch in group {
        let v = match ch {
          c if c >= '0' && c <= '9' => c.to_int() - '0'.to_int()
          c if c >= 'a' && c <= 'f' => c.to_int() - 'a'.to_int() + 10
          c if c >= 'A' && c <= 'F' => c.to_int() - 'A'.to_int() + 10
          _ => 0
        }
        value = value * 16 + v
      }
      out.push(value)
    }
  }
  let groups : Array[Int32] = []
  match text.find("::") {
    Some(i) => {
      let left : Array[Int32] = []
      parse_group(text[0:i][:], left)
      let right : Array[Int32] = []
      parse_group(text[i + 2:text.length()][:], right)
      let zeros = 8 - left.length() - right.length()
      for g in left {
        groups.push(g)
      }
      for _ in 0..<zeros {
        groups.push(0)
      }
      for g in right {
        groups.push(g)
      }
    }
    None => parse_group(text[:], groups)
  }
  for i in 0..<8 {
    let g = if i < groups.length() { groups[i] } else { 0 }
    bytes[i * 2] = ((g >> 8) & 0xFF).to_byte()
    bytes[i * 2 + 1] = (g & 0xFF).to_byte()
  }
  Bytes::from_array(bytes[:])
}

///|
/// Parses a bencoded HTTP tracker announce response.
pub fn parse_http_response(
  body : Bytes,
) -> AnnounceResponse raise @common.BtError {
  let decoded = @bencode.decode(body) catch {
    @common.BtError::Bencode(m) =>
      raise @common.BtError::Tracker("invalid bencode: \{m}")
    _ => raise @common.BtError::Tracker("invalid bencode response")
  }
  let dict = match decoded {
    @bencode.Dict(d) => d
    _ => raise @common.BtError::Tracker("tracker response must be a dictionary")
  }
  match @bencode.dict_get_bytes(dict, "failure reason") {
    Some(reason) => raise @common.BtError::Tracker(lossy(reason))
    None => ()
  }
  let interval = match value_opt_int(dict, "interval") {
    Some(v) if v > 0L && v <= 2147483647L => v.to_int()
    _ => raise @common.BtError::Tracker("tracker response missing interval")
  }
  let min_interval = match value_opt_int(dict, "min interval") {
    Some(v) if v > 0L && v <= 2147483647L => Some(v.to_int())
    _ => None
  }
  let complete = match value_opt_int(dict, "complete") {
    Some(v) => v.to_int()
    None => 0
  }
  let incomplete = match value_opt_int(dict, "incomplete") {
    Some(v) => v.to_int()
    None => 0
  }
  let tracker_id = @bencode.dict_get_string(dict, "tracker id")
  let warning_message = @bencode.dict_get_string(dict, "warning message")
  let peers : Array[@common.PeerAddress] = []
  match @bencode.dict_get_str(dict, "peers") {
    Some(@bencode.Bytes(b)) => {
      if b.length() % 6 != 0 {
        raise @common.BtError::Tracker(
          "compact peers length is not a multiple of 6",
        )
      }
      for peer in @common.parse_compact_peers_v4(b) {
        peers.push(peer)
      }
    }
    Some(@bencode.List(items)) =>
      for peer in parse_peer_dicts(items) {
        peers.push(peer)
      }
    Some(_) =>
      raise @common.BtError::Tracker("peers field has unsupported type")
    None => ()
  }
  match @bencode.dict_get_str(dict, "peers6") {
    Some(@bencode.Bytes(b)) => {
      if b.length() % 18 != 0 {
        raise @common.BtError::Tracker(
          "compact peers6 length is not a multiple of 18",
        )
      }
      for peer in @common.parse_compact_peers_v6(b) {
        peers.push(peer)
      }
    }
    Some(_) =>
      raise @common.BtError::Tracker("peers6 field must be a byte string")
    None => ()
  }
  {
    interval,
    min_interval,
    tracker_id,
    complete,
    incomplete,
    peers,
    warning_message,
  }
}
