///|
fn write_u16_be(buf : Array[Byte], value : Int32) -> Unit {
  buf.push(((value >> 8) & 0xFF).to_byte())
  buf.push((value & 0xFF).to_byte())
}

///|
fn write_u32_be(buf : Array[Byte], value : Int64) -> Unit {
  buf.push(((value >> 24) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 16) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 8) & 0xFFL).to_int().to_byte())
  buf.push((value & 0xFFL).to_int().to_byte())
}

///|
fn write_u64_be(buf : Array[Byte], value : Int64) -> Unit {
  buf.push(((value >> 56) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 48) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 40) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 32) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 24) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 16) & 0xFFL).to_int().to_byte())
  buf.push(((value >> 8) & 0xFFL).to_int().to_byte())
  buf.push((value & 0xFFL).to_int().to_byte())
}

///|
fn read_u32_be_checked(
  data : Bytes,
  offset : Int32,
) -> Int64 raise @common.BtError {
  match @common.read_u32_be(data, offset) {
    Some(v) => v
    None => raise @common.BtError::Tracker("truncated UDP tracker packet")
  }
}

///|
fn read_u64_be_checked(
  data : Bytes,
  offset : Int32,
) -> Int64 raise @common.BtError {
  match @common.read_u64_be(data, offset) {
    Some(v) => v
    None => raise @common.BtError::Tracker("truncated UDP tracker packet")
  }
}

///|
/// BEP 15 connection request packet (16 bytes).
pub fn build_udp_connect_request(transaction_id : Int32) -> Bytes {
  let buf : Array[Byte] = []
  write_u64_be(buf, 0x41727101980L)
  write_u32_be(buf, 0L)
  write_u32_be(buf, transaction_id.to_int64() & 0xFFFFFFFFL)
  Bytes::from_array(buf[:])
}

///|
/// Parses a BEP 15 connection response and returns the connection id.
pub fn parse_udp_connect_response(
  packet : Bytes,
  transaction_id : Int32,
) -> Int64 raise @common.BtError {
  if packet.length() < 16 {
    raise @common.BtError::Tracker("UDP connect response too short")
  }
  let action = read_u32_be_checked(packet, 0)
  let tid = read_u32_be_checked(packet, 4)
  if action == 3L {
    raise @common.BtError::Tracker(udp_error_message(packet))
  }
  if action != 0L {
    raise @common.BtError::Tracker("unexpected UDP action: \{action}")
  }
  if tid != (transaction_id.to_int64() & 0xFFFFFFFFL) {
    raise @common.BtError::Tracker("UDP transaction id mismatch")
  }
  read_u64_be_checked(packet, 8)
}

///|
fn udp_error_message(packet : Bytes) -> String {
  if packet.length() <= 8 {
    "UDP tracker error"
  } else {
    @utf8.decode_lossy(packet[8:].to_owned()[:])
  }
}

///|
/// BEP 15 announce request packet (98 bytes).
pub fn build_udp_announce_request(
  connection_id : Int64,
  req : AnnounceRequest,
  transaction_id : Int32,
) -> Bytes raise @common.BtError {
  validate_request(req)
  let event : Int64 = match req.event {
    None => 0L
    Completed => 1L
    Started => 2L
    Stopped => 3L
  }
  let key = match req.key {
    Some(k) => k.to_int64() & 0xFFFFFFFFL
    None => 0L
  }
  let num_want = if req.num_want < 0 {
    0xFFFFFFFFL
  } else {
    req.num_want.to_int64() & 0xFFFFFFFFL
  }
  let ip = match req.ip {
    Some(text) =>
      match @common.parse_ipv4(text) {
        Some(b) => {
          let arr = b.to_array()
          ((arr[0].to_int() << 24) |
          (arr[1].to_int() << 16) |
          (arr[2].to_int() << 8) |
          arr[3].to_int()).to_int64() &
          0xFFFFFFFFL
        }
        None => 0L
      }
    None => 0L
  }
  let buf : Array[Byte] = []
  write_u64_be(buf, connection_id)
  write_u32_be(buf, 1L)
  write_u32_be(buf, transaction_id.to_int64() & 0xFFFFFFFFL)
  for b in req.info_hash {
    buf.push(b)
  }
  for b in req.peer_id {
    buf.push(b)
  }
  write_u64_be(buf, req.downloaded)
  write_u64_be(buf, req.left)
  write_u64_be(buf, req.uploaded)
  write_u32_be(buf, event)
  write_u32_be(buf, ip)
  write_u32_be(buf, key)
  write_u32_be(buf, num_want)
  write_u16_be(buf, req.port.to_int())
  Bytes::from_array(buf[:])
}

///|
/// Parses a BEP 15 announce response packet.
pub fn parse_udp_announce_response(
  packet : Bytes,
  transaction_id : Int32,
) -> AnnounceResponse raise @common.BtError {
  if packet.length() < 20 {
    raise @common.BtError::Tracker("UDP announce response too short")
  }
  let action = read_u32_be_checked(packet, 0)
  let tid = read_u32_be_checked(packet, 4)
  if action == 3L {
    raise @common.BtError::Tracker(udp_error_message(packet))
  }
  if action != 1L {
    raise @common.BtError::Tracker("unexpected UDP action: \{action}")
  }
  if tid != (transaction_id.to_int64() & 0xFFFFFFFFL) {
    raise @common.BtError::Tracker("UDP transaction id mismatch")
  }
  let interval = read_u32_be_checked(packet, 8)
  let leechers = read_u32_be_checked(packet, 12)
  let seeders = read_u32_be_checked(packet, 16)
  let peer_bytes = packet[20:packet.length()].to_owned()
  if peer_bytes.length() % 6 != 0 {
    raise @common.BtError::Tracker(
      "UDP announce peers length is not a multiple of 6",
    )
  }
  let peers = @common.parse_compact_peers_v4(peer_bytes)
  {
    interval: interval.to_int(),
    min_interval: None,
    tracker_id: None,
    complete: seeders.to_int(),
    incomplete: leechers.to_int(),
    peers,
    warning_message: None,
  }
}

///|
/// Parses `udp://host:port[/path]` into `(host, port)`.
pub fn parse_udp_tracker_url(
  url : String,
) -> (String, UInt16) raise @common.BtError {
  if !url.to_lower().has_prefix("udp://") {
    raise @common.BtError::InvalidUri("UDP tracker URL must start with udp://")
  }
  let rest = url[6:url.length()].to_owned()
  let authority = match rest.find("/") {
    Some(i) => rest[0:i].to_owned()
    None => rest
  }
  if authority.length() == 0 {
    raise @common.BtError::InvalidUri("UDP tracker URL missing host")
  }
  let (host, port_text) = if authority.has_prefix("[") {
    match authority.find("]") {
      Some(close) => {
        if close + 1 >= authority.length() || authority[close + 1] != ':' {
          raise @common.BtError::InvalidUri("UDP tracker URL missing port")
        }
        (
          authority[1:close].to_owned(),
          authority[close + 2:authority.length()].to_owned(),
        )
      }
      None => raise @common.BtError::InvalidUri("unterminated IPv6 host")
    }
  } else {
    match authority.rev_find(":") {
      Some(colon) =>
        (
          authority[0:colon].to_owned(),
          authority[colon + 1:authority.length()].to_owned(),
        )
      None => raise @common.BtError::InvalidUri("UDP tracker URL missing port")
    }
  }
  if host.length() == 0 {
    raise @common.BtError::InvalidUri("UDP tracker URL missing host")
  }
  let mut port = 0
  for ch in port_text {
    if ch < '0' || ch > '9' {
      raise @common.BtError::InvalidUri("invalid UDP tracker port")
    }
    port = port * 10 + (ch.to_int() - '0'.to_int())
    if port > 65535 {
      raise @common.BtError::InvalidUri("UDP tracker port out of range")
    }
  }
  if port == 0 {
    raise @common.BtError::InvalidUri("UDP tracker port out of range")
  }
  (host, port.to_uint16())
}
