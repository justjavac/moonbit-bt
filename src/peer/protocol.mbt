///|
/// Protocol string from BEP 3.
pub const PROTOCOL : String = "BitTorrent protocol"

///|
pub const HANDSHAKE_LENGTH : Int32 = 68

///|
pub const BLOCK_SIZE : Int32 = 16384

///|
pub const METADATA_PIECE_SIZE : Int32 = 16384

///|
pub const MAX_MESSAGE_LENGTH : Int32 = 8 * 1024 * 1024

///|
/// Generates a 20-byte peer id using the `-MB0001-` Azureus-style prefix.
pub fn generate_peer_id() -> Bytes {
  let alphabet = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
  let out : Array[Byte] = []
  for b in b"-MB0001-" {
    out.push(b)
  }
  for _ in 0..<12 {
    let idx = @random.int32(limit=62)
    out.push(alphabet[idx.to_int()])
  }
  Bytes::from_array(out[:])
}

///|
/// 8-byte handshake reserved bits.
fn opt_flag(v : Bool?) -> Bool {
  match v {
    Some(b) => b
    None => false
  }
}

///|
pub fn make_reserved(
  extended? : Bool,
  dht? : Bool,
  fast? : Bool,
  v2? : Bool,
) -> Bytes {
  let arr = FixedArray::make(8, b"\x00"[0])
  if opt_flag(extended) {
    arr[5] = (arr[5].to_int() | 0x10).to_byte()
  }
  if opt_flag(dht) {
    arr[7] = (arr[7].to_int() | 0x01).to_byte()
  }
  if opt_flag(fast) {
    arr[7] = (arr[7].to_int() | 0x04).to_byte()
  }
  if opt_flag(v2) {
    arr[7] = (arr[7].to_int() | 0x10).to_byte()
  }
  Bytes::from_array(arr[:])
}

///|
#derive(Eq, Debug)
pub(all) struct Handshake {
  info_hash : Bytes
  peer_id : Bytes
  reserved : Bytes
}

///|
pub fn Handshake::new(
  info_hash : Bytes,
  peer_id : Bytes,
  extended? : Bool,
  dht? : Bool,
  fast? : Bool,
  v2? : Bool,
) -> Handshake {
  { info_hash, peer_id, reserved: make_reserved(extended?, dht?, fast?, v2?), }
}

///|
pub fn Handshake::encode(self : Handshake) -> Bytes {
  let arr : Array[Byte] = []
  arr.push((19).to_int().to_byte())
  for b in @utf8.encode(PROTOCOL[:]) {
    arr.push(b)
  }
  for i in 0..<8 {
    arr.push(
      if i < self.reserved.length() {
        self.reserved[i]
      } else {
        b"\x00"[0]
      },
    )
  }
  for b in self.info_hash {
    arr.push(b)
  }
  for b in self.peer_id {
    arr.push(b)
  }
  Bytes::from_array(arr[:])
}

///|
pub fn Handshake::decode(data : Bytes) -> Handshake raise @common.BtError {
  if data.length() < HANDSHAKE_LENGTH {
    raise @common.BtError::Peer("handshake is shorter than 68 bytes")
  }
  if data[0].to_int() != 19 {
    raise @common.BtError::Peer("invalid handshake protocol length")
  }
  let protocol = data[1:20].to_owned()
  if !protocol.equal(@utf8.encode(PROTOCOL[:])) {
    raise @common.BtError::Peer("invalid handshake protocol string")
  }
  {
    info_hash: data[28:48].to_owned(),
    peer_id: data[48:68].to_owned(),
    reserved: data[20:28].to_owned(),
  }
}

///|
pub fn Handshake::supports_extension(self : Handshake) -> Bool {
  self.reserved.length() >= 6 && (self.reserved[5].to_int() & 0x10) != 0
}

///|
pub fn Handshake::supports_dht(self : Handshake) -> Bool {
  self.reserved.length() >= 8 && (self.reserved[7].to_int() & 0x01) != 0
}

///|
pub fn Handshake::supports_fast(self : Handshake) -> Bool {
  self.reserved.length() >= 8 && (self.reserved[7].to_int() & 0x04) != 0
}

///|
pub fn Handshake::supports_v2(self : Handshake) -> Bool {
  self.reserved.length() >= 8 && (self.reserved[7].to_int() & 0x10) != 0
}

///|
/// Piece availability bitfield; bit 0 is the high bit of byte 0.
#derive(Eq, Debug)
pub(all) struct Bitfield {
  piece_count : Int32
  bytes : Array[Byte]
}

///|
pub fn Bitfield::new(piece_count : Int32) -> Bitfield {
  let byte_count = if piece_count <= 0 { 0 } else { (piece_count + 7) / 8 }
  let arr : Array[Byte] = []
  for _ in 0..<byte_count {
    arr.push(b"\x00"[0])
  }
  { piece_count, bytes: arr, }
}

///|
pub fn Bitfield::from_bytes(
  data : Bytes,
  piece_count : Int32,
) -> Bitfield raise @common.BtError {
  let expected = if piece_count <= 0 { 0 } else { (piece_count + 7) / 8 }
  if data.length() != expected {
    raise @common.BtError::Protocol(
      "bitfield length \{data.length()} does not match piece count \{piece_count}",
    )
  }
  let arr : Array[Byte] = []
  for b in data {
    arr.push(b)
  }
  // Spare bits must be zero.
  if piece_count > 0 && piece_count % 8 != 0 {
    let spare = 8 - piece_count % 8
    let mask = (1 << spare) - 1
    let last = arr[arr.length() - 1].to_int()
    if (last & mask) != 0 {
      raise @common.BtError::Protocol("bitfield has non-zero spare bits")
    }
  }
  { piece_count, bytes: arr, }
}

///|
pub fn Bitfield::get(self : Bitfield, index : Int32) -> Bool {
  if index < 0 || index >= self.piece_count {
    return false
  }
  let byte_index = index / 8
  let mask = 1 << (7 - index % 8)
  (self.bytes[byte_index].to_int() & mask) != 0
}

///|
pub fn Bitfield::set(self : Bitfield, index : Int32) -> Unit {
  if index < 0 || index >= self.piece_count {
    return
  }
  let byte_index = index / 8
  let mask = 1 << (7 - index % 8)
  self.bytes[byte_index] = (self.bytes[byte_index].to_int() | mask).to_byte()
}

///|
pub fn Bitfield::count(self : Bitfield) -> Int32 {
  let mut n = 0
  for i in 0..<self.piece_count {
    if self.get(i) {
      n += 1
    }
  }
  n
}

///|
pub fn Bitfield::has_all(self : Bitfield) -> Bool {
  self.count() == self.piece_count
}

///|
pub fn Bitfield::to_bytes(self : Bitfield) -> Bytes {
  Bytes::from_array(self.bytes[:])
}

///|
fn read_u32(data : Bytes, offset : Int32) -> Int32 raise @common.BtError {
  match @common.read_u32_be(data, offset) {
    Some(v) => v.to_int()
    None => raise @common.BtError::Peer("truncated peer message")
  }
}

///|
fn write_u32_be(out : Array[Byte], value : Int64) -> Unit {
  out.push(((value >> 24) & 0xFFL).to_int().to_byte())
  out.push(((value >> 16) & 0xFFL).to_int().to_byte())
  out.push(((value >> 8) & 0xFFL).to_int().to_byte())
  out.push((value & 0xFFL).to_int().to_byte())
}

///|
fn int32_bits(v : Int32) -> Int64 {
  v.to_int64() & 0xFFFFFFFFL
}

///|
fn int32_payload(out : Array[Byte], values : Array[Int32]) -> Unit {
  for v in values {
    write_u32_be(out, int32_bits(v))
  }
}

///|
/// BitTorrent peer wire message, including BEP 10 extended messages and BEP 52
/// v2 hash messages.
#derive(Eq, Debug)
pub(all) enum PeerMessage {
  KeepAlive
  Choke
  Unchoke
  Interested
  NotInterested
  Have(Int32)
  Bitfield(Bytes)
  Request(Int32, Int32, Int32)
  Piece(Int32, Int32, Bytes)
  Cancel(Int32, Int32, Int32)
  Port(UInt16)
  Reject(Int32, Int32, Int32)
  Extended(Byte, Bytes)
  HashRequest(Bytes, Int32, Int32, Int32, Int32)
  Hashes(Bytes, Int32, Int32, Int32, Int32, Bytes)
  HashReject(Bytes, Int32, Int32, Int32, Int32)
}

///|
fn message_body(
  msg : PeerMessage,
) -> (Byte?, Array[Byte]) raise @common.BtError {
  match msg {
    KeepAlive => (None, [])
    Choke => (Some((0).to_int().to_byte()), [])
    Unchoke => (Some((1).to_int().to_byte()), [])
    Interested => (Some((2).to_int().to_byte()), [])
    NotInterested => (Some((3).to_int().to_byte()), [])
    Have(index) => {
      let arr : Array[Byte] = []
      int32_payload(arr, [index])
      (Some((4).to_int().to_byte()), arr)
    }
    Bitfield(bytes) => {
      let arr : Array[Byte] = []
      for b in bytes {
        arr.push(b)
      }
      (Some((5).to_int().to_byte()), arr)
    }
    Request(index, begin, length) => {
      let arr : Array[Byte] = []
      int32_payload(arr, [index, begin, length])
      (Some((6).to_int().to_byte()), arr)
    }
    Piece(index, begin, block) => {
      let arr : Array[Byte] = []
      int32_payload(arr, [index, begin])
      for b in block {
        arr.push(b)
      }
      (Some((7).to_int().to_byte()), arr)
    }
    Cancel(index, begin, length) => {
      let arr : Array[Byte] = []
      int32_payload(arr, [index, begin, length])
      (Some((8).to_int().to_byte()), arr)
    }
    Port(port) => {
      let arr : Array[Byte] = []
      arr.push(((port.to_int() >> 8) & 0xFF).to_byte())
      arr.push((port.to_int() & 0xFF).to_byte())
      (Some((9).to_int().to_byte()), arr)
    }
    Reject(index, begin, length) => {
      let arr : Array[Byte] = []
      int32_payload(arr, [index, begin, length])
      (Some((16).to_int().to_byte()), arr)
    }
    Extended(ext_id, payload) => {
      let arr : Array[Byte] = [ext_id]
      for b in payload {
        arr.push(b)
      }
      (Some((20).to_int().to_byte()), arr)
    }
    HashRequest(root, base, index, length, proof) => {
      if root.length() != 32 {
        raise @common.BtError::Peer("hash request root must be 32 bytes")
      }
      let arr : Array[Byte] = []
      for b in root {
        arr.push(b)
      }
      int32_payload(arr, [base, index, length, proof])
      (Some((21).to_int().to_byte()), arr)
    }
    Hashes(root, base, index, length, proof, hashes) => {
      if root.length() != 32 {
        raise @common.BtError::Peer("hashes root must be 32 bytes")
      }
      let arr : Array[Byte] = []
      for b in root {
        arr.push(b)
      }
      int32_payload(arr, [base, index, length, proof])
      for b in hashes {
        arr.push(b)
      }
      (Some((22).to_int().to_byte()), arr)
    }
    HashReject(root, base, index, length, proof) => {
      if root.length() != 32 {
        raise @common.BtError::Peer("hash reject root must be 32 bytes")
      }
      let arr : Array[Byte] = []
      for b in root {
        arr.push(b)
      }
      int32_payload(arr, [base, index, length, proof])
      (Some((23).to_int().to_byte()), arr)
    }
  }
}

///|
/// Encodes a message including its 4-byte length prefix.
pub fn PeerMessage::encode(self : PeerMessage) -> Bytes raise @common.BtError {
  let (id, body) = message_body(self)
  let arr : Array[Byte] = []
  match id {
    None => {
      arr.push(b"\x00"[0])
      arr.push(b"\x00"[0])
      arr.push(b"\x00"[0])
      arr.push(b"\x00"[0])
    }
    Some(id_byte) => {
      let len = body.length() + 1
      write_u32_be(arr, len.to_int64())
      arr.push(id_byte)
      for b in body {
        arr.push(b)
      }
    }
  }
  Bytes::from_array(arr[:])
}

///|
/// Total bytes required for the next complete message frame, or None if fewer
/// than 4 bytes are available. Returns 4 for a keepalive frame.
pub fn frame_length(data : Bytes) -> Int32? {
  if data.length() < 4 {
    return None
  }
  let len = read_u32(data, 0) catch { _ => return None }
  if len == 0 {
    Some(4)
  } else {
    Some(4 + len)
  }
}

///|
/// Decodes one complete length-prefixed peer message and returns the message
/// plus the number of bytes consumed.
pub fn PeerMessage::decode(
  data : Bytes,
) -> (PeerMessage, Int32) raise @common.BtError {
  if data.length() < 4 {
    raise @common.BtError::Peer("truncated peer message length")
  }
  let length = read_u32(data, 0)
  if length < 0 || length > MAX_MESSAGE_LENGTH {
    raise @common.BtError::Protocol("peer message length out of range")
  }
  if length == 0 {
    return (KeepAlive, 4)
  }
  if data.length() < 4 + length {
    raise @common.BtError::Peer("truncated peer message body")
  }
  let id = data[4].to_int()
  let payload = data[5:4 + length].to_owned()
  let msg : PeerMessage = match id {
    0 => {
      check_empty(payload, "choke")
      Choke
    }
    1 => {
      check_empty(payload, "unchoke")
      Unchoke
    }
    2 => {
      check_empty(payload, "interested")
      Interested
    }
    3 => {
      check_empty(payload, "not interested")
      NotInterested
    }
    4 => {
      check_len(payload, 4, "have")
      Have(read_u32(payload, 0))
    }
    5 => Bitfield(payload)
    6 => {
      check_len(payload, 12, "request")
      Request(read_u32(payload, 0), read_u32(payload, 4), read_u32(payload, 8))
    }
    7 => {
      if payload.length() < 8 {
        raise @common.BtError::Peer("piece message too short")
      }
      Piece(
        read_u32(payload, 0),
        read_u32(payload, 4),
        payload[8:payload.length()].to_owned(),
      )
    }
    8 => {
      check_len(payload, 12, "cancel")
      Cancel(read_u32(payload, 0), read_u32(payload, 4), read_u32(payload, 8))
    }
    9 => {
      check_len(payload, 2, "port")
      let port = ((payload[0].to_int() << 8) | payload[1].to_int()).to_uint16()
      Port(port)
    }
    16 => {
      check_len(payload, 12, "reject")
      Reject(read_u32(payload, 0), read_u32(payload, 4), read_u32(payload, 8))
    }
    20 => {
      if payload.length() < 1 {
        raise @common.BtError::Peer("extended message missing extension id")
      }
      Extended(payload[0], payload[1:payload.length()].to_owned())
    }
    21 => {
      check_len(payload, 48, "hash request")
      let root = payload[0:32].to_owned()
      HashRequest(
        root,
        read_u32(payload, 32),
        read_u32(payload, 36),
        read_u32(payload, 40),
        read_u32(payload, 44),
      )
    }
    22 => {
      if payload.length() < 48 {
        raise @common.BtError::Peer("hashes message too short")
      }
      let root = payload[0:32].to_owned()
      Hashes(
        root,
        read_u32(payload, 32),
        read_u32(payload, 36),
        read_u32(payload, 40),
        read_u32(payload, 44),
        payload[48:payload.length()].to_owned(),
      )
    }
    23 => {
      check_len(payload, 48, "hash reject")
      let root = payload[0:32].to_owned()
      HashReject(
        root,
        read_u32(payload, 32),
        read_u32(payload, 36),
        read_u32(payload, 40),
        read_u32(payload, 44),
      )
    }
    _ => raise @common.BtError::Protocol("unknown peer message id \{id}")
  }
  (msg, 4 + length)
}

///|
fn check_empty(payload : Bytes, what : String) -> Unit raise @common.BtError {
  if payload.length() != 0 {
    raise @common.BtError::Protocol("\{what} message must have no payload")
  }
}

///|
fn check_len(
  payload : Bytes,
  expected : Int32,
  what : String,
) -> Unit raise @common.BtError {
  if payload.length() != expected {
    raise @common.BtError::Protocol(
      "\{what} message has payload length \{payload.length()}, expected \{expected}",
    )
  }
}

///|
/// Decoded BEP 10 extended handshake.
pub(all) struct ExtendedHandshake {
  m : Map[String, Byte]
  metadata_size : Int32?
  port : UInt16?
  version : String?
  reqq : Int32?
}

///|
pub fn parse_extended_handshake(
  payload : Bytes,
) -> ExtendedHandshake raise @common.BtError {
  let decoded = @bencode.decode(payload) catch {
    @common.BtError::Bencode(m) =>
      raise @common.BtError::Protocol("invalid extended handshake: \{m}")
    _ => raise @common.BtError::Protocol("invalid extended handshake")
  }
  let dict = match decoded {
    @bencode.Dict(d) => d
    _ =>
      raise @common.BtError::Protocol("extended handshake must be a dictionary")
  }
  let m : Map[String, Byte] = Map([])
  match @bencode.dict_get_dict(dict, "m") {
    Some(md) =>
      for entry in md {
        let name = @utf8.decode_lossy(entry.0[:])
        match entry.1 {
          @bencode.Int(v) =>
            if v >= 0L && v <= 255L {
              m.set(name, v.to_int().to_byte())
            }
          _ => ()
        }
      }
    None => ()
  }
  let metadata_size = match @bencode.dict_get_int(dict, "metadata_size") {
    Some(v) if v > 0L && v <= 32 * 1024 * 1024L => Some(v.to_int())
    _ => None
  }
  let port = match @bencode.dict_get_int(dict, "p") {
    Some(v) if v > 0L && v <= 65535L => Some(v.to_int().to_uint16())
    _ => None
  }
  let version = @bencode.dict_get_string(dict, "v")
  let reqq = match @bencode.dict_get_int(dict, "reqq") {
    Some(v) if v >= 0L && v <= 2147483647L => Some(v.to_int())
    _ => None
  }
  { m, metadata_size, port, version, reqq, }
}

///|
pub fn ExtendedHandshake::ut_metadata_id(self : ExtendedHandshake) -> Byte? {
  self.m.get("ut_metadata")
}

///|
/// Encodes our extended handshake advertising ut_metadata with id 1.
pub fn encode_extended_handshake(
  metadata_size? : Int32,
  port? : UInt16,
) -> Bytes {
  let entries : Array[(Bytes, @bencode.BValue)] = []
  let m_entries : Array[(Bytes, @bencode.BValue)] = [
    (b"ut_metadata", @bencode.BValue::Int(1L)),
  ]
  entries.push((b"m", @bencode.BValue::Dict(m_entries)))
  match metadata_size {
    Some(size) =>
      entries.push((b"metadata_size", @bencode.BValue::Int(size.to_int64())))
    None => ()
  }
  match port {
    Some(p) => entries.push((b"p", @bencode.BValue::Int(p.to_int64())))
    None => ()
  }
  entries.push((b"v", @bencode.BValue::Bytes(b"moonbit-bt/0.1.0")))
  entries.push((b"reqq", @bencode.BValue::Int(250L)))
  @bencode.encode(@bencode.BValue::Dict(entries))
}

///|
/// BEP 9 ut_metadata message.
#derive(Eq, Debug)
pub(all) enum MetadataMessage {
  Request(Int32)
  Data(Int32, Int32, Bytes)
  Reject(Int32)
}

///|
pub fn encode_metadata_message(msg : MetadataMessage) -> Bytes {
  match msg {
    Request(piece) =>
      @bencode.encode(
        @bencode.BValue::Dict([
          (b"msg_type", @bencode.BValue::Int(0L)),
          (b"piece", @bencode.BValue::Int(piece.to_int64())),
        ]),
      )
    Data(piece, total_size, data) => {
      let header = @bencode.encode(
        @bencode.BValue::Dict([
          (b"msg_type", @bencode.BValue::Int(1L)),
          (b"piece", @bencode.BValue::Int(piece.to_int64())),
          (b"total_size", @bencode.BValue::Int(total_size.to_int64())),
        ]),
      )
      header + data
    }
    Reject(piece) =>
      @bencode.encode(
        @bencode.BValue::Dict([
          (b"msg_type", @bencode.BValue::Int(2L)),
          (b"piece", @bencode.BValue::Int(piece.to_int64())),
        ]),
      )
  }
}

///|
pub fn parse_metadata_message(
  payload : Bytes,
) -> MetadataMessage raise @common.BtError {
  let (value, consumed) = @bencode.decode_prefix(payload) catch {
    @common.BtError::Bencode(m) =>
      raise @common.BtError::Protocol("invalid ut_metadata message: \{m}")
    _ => raise @common.BtError::Protocol("invalid ut_metadata message")
  }
  let dict = match value {
    @bencode.Dict(d) => d
    _ => raise @common.BtError::Protocol("ut_metadata message must be a dict")
  }
  let msg_type = match @bencode.dict_get_int(dict, "msg_type") {
    Some(v) => v
    None => raise @common.BtError::Protocol("ut_metadata missing msg_type")
  }
  let piece = match @bencode.dict_get_int(dict, "piece") {
    Some(v) if v >= 0L && v <= 2147483647L => v.to_int()
    _ => raise @common.BtError::Protocol("ut_metadata missing valid piece")
  }
  match msg_type {
    0L => {
      if consumed != payload.length() {
        raise @common.BtError::Protocol("ut_metadata request has trailing data")
      }
      Request(piece)
    }
    1L => {
      let total_size = match @bencode.dict_get_int(dict, "total_size") {
        Some(v) if v > 0L && v <= 32 * 1024 * 1024L => v.to_int()
        _ =>
          raise @common.BtError::Protocol(
            "ut_metadata data missing valid total_size",
          )
      }
      let data = payload[consumed:payload.length()].to_owned()
      Data(piece, total_size, data)
    }
    2L => {
      if consumed != payload.length() {
        raise @common.BtError::Protocol("ut_metadata reject has trailing data")
      }
      Reject(piece)
    }
    _ =>
      raise @common.BtError::Protocol(
        "unknown ut_metadata msg_type \{msg_type}",
      )
  }
}

///|
/// Parses `host:port` or `[v6]:port` into its parts.
pub fn parse_peer_addr(addr : String) -> (String, UInt16) raise @common.BtError {
  let (host, port_text) = if addr.has_prefix("[") {
    match addr.find("]") {
      Some(close) => {
        if close + 1 >= addr.length() || addr[close + 1] != ':' {
          raise @common.BtError::InvalidUri(
            "missing port in peer address: \{addr}",
          )
        }
        (addr[1:close].to_owned(), addr[close + 2:addr.length()].to_owned())
      }
      None =>
        raise @common.BtError::InvalidUri("unterminated IPv6 address: \{addr}")
    }
  } else {
    match addr.rev_find(":") {
      Some(colon) =>
        (addr[0:colon].to_owned(), addr[colon + 1:addr.length()].to_owned())
      None =>
        raise @common.BtError::InvalidUri(
          "missing port in peer address: \{addr}",
        )
    }
  }
  if host.length() == 0 || port_text.length() == 0 {
    raise @common.BtError::InvalidUri("invalid peer address: \{addr}")
  }
  let mut port = 0
  for ch in port_text {
    if ch < '0' || ch > '9' {
      raise @common.BtError::InvalidUri("invalid peer port: \{addr}")
    }
    port = port * 10 + (ch.to_int() - '0'.to_int())
    if port > 65535 {
      raise @common.BtError::InvalidUri("peer port out of range: \{addr}")
    }
  }
  if port == 0 {
    raise @common.BtError::InvalidUri("peer port out of range: \{addr}")
  }
  (host, port.to_uint16())
}
