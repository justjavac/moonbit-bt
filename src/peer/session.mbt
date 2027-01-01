///|
fn map_peer_io_error(what : String, e : Error) -> @common.BtError {
  match e {
    @async.TimeoutError => @common.BtError::Timeout(what)
    _ => @common.BtError::Network(what)
  }
}

///|
async fn read_exact_bytes(
  tcp : @socket.Tcp,
  n : Int32,
  timeout_ms : Int32,
  what : String,
) -> Bytes raise @common.BtError {
  @async.with_timeout(timeout_ms, () => tcp.read_exactly(n)) catch {
    e => raise map_peer_io_error(what, e)
  }
}

///|
/// An established BitTorrent peer wire session (BEP 3 + BEP 10 + BEP 9).
pub(all) struct PeerSession {
  tcp : @socket.Tcp
  info_hash : Bytes
  peer_id : Bytes
  remote_peer_id : Bytes?
  remote_reserved : Bytes
  mut remote_extended : ExtendedHandshake?
}

///|
pub fn PeerSession::remote_peer_id(self : PeerSession) -> Bytes? {
  self.remote_peer_id
}

///|
pub fn PeerSession::remote_supports_extension(self : PeerSession) -> Bool {
  self.remote_reserved.length() >= 6 &&
  (self.remote_reserved[5].to_int() & 0x10) != 0
}

///|
pub fn PeerSession::remote_supports_v2(self : PeerSession) -> Bool {
  self.remote_reserved.length() >= 8 &&
  (self.remote_reserved[7].to_int() & 0x10) != 0
}

///|
pub fn PeerSession::remote_extended_handshake(
  self : PeerSession,
) -> ExtendedHandshake? {
  self.remote_extended
}

///|
/// Connects to a peer, performs the handshake and sends our BEP 10 extended
/// handshake.
pub async fn PeerSession::connect(
  addr : String,
  info_hash : Bytes,
  peer_id : Bytes,
  timeout_ms? : Int32,
) -> PeerSession raise @common.BtError {
  let limit = match timeout_ms {
    Some(t) => t
    None => 10000
  }
  let (host, port) = parse_peer_addr(addr)
  let tcp = @async.with_timeout(limit, () => {
    @socket.Tcp::connect_to_host(host[:], port~)
  }) catch {
    e => raise map_peer_io_error("peer TCP connect failed", e)
  }
  errdefer tcp.close()
  let hs = Handshake::new(
    info_hash,
    peer_id,
    extended=true,
    dht=true,
    fast=true,
    v2=true,
  )
  let encoded = hs.encode()
  @async.with_timeout(limit, () => tcp.write(encoded[:])) catch {
    e => raise map_peer_io_error("peer handshake write failed", e)
  }
  let remote_bytes = read_exact_bytes(
    tcp, 68, limit, "peer handshake read failed",
  )
  let remote = Handshake::decode(remote_bytes)
  if !remote.info_hash.equal(info_hash) {
    raise @common.BtError::Protocol("peer handshake info hash mismatch")
  }
  let session : PeerSession = {
    tcp,
    info_hash,
    peer_id,
    remote_peer_id: Some(remote.peer_id),
    remote_reserved: remote.reserved,
    remote_extended: None,
  }
  if session.remote_supports_extension() {
    session.send_extended_handshake() catch {
      _ => ()
    }
  }
  session
}

///|
pub fn PeerSession::close(self : PeerSession) -> Unit {
  self.tcp.close()
}

///|
/// Sends a peer message (including the length prefix).
pub async fn PeerSession::send(
  self : PeerSession,
  msg : PeerMessage,
) -> Unit raise @common.BtError {
  let bytes = msg.encode()
  @async.with_timeout(10000, () => self.tcp.write(bytes[:])) catch {
    e => raise map_peer_io_error("peer message send failed", e)
  }
}

///|
/// Sends our BEP 10 extended handshake advertising ut_metadata.
pub async fn PeerSession::send_extended_handshake(
  self : PeerSession,
  metadata_size? : Int32,
  port? : UInt16,
) -> Unit raise @common.BtError {
  let payload = encode_extended_handshake(metadata_size?, port?)
  self.send(Extended((0).to_int().to_byte(), payload))
}

///|
/// Reads one complete peer message.
pub async fn PeerSession::read_message(
  self : PeerSession,
  timeout_ms? : Int32,
) -> PeerMessage raise @common.BtError {
  let limit = match timeout_ms {
    Some(t) => t
    None => 10000
  }
  let len_bytes = read_exact_bytes(
    self.tcp,
    4,
    limit,
    "peer message length read failed",
  )
  let length = match @common.read_u32_be(len_bytes, 0) {
    Some(v) if v >= 0L && v <= MAX_MESSAGE_LENGTH.to_int64() => v.to_int()
    _ => raise @common.BtError::Protocol("invalid peer message length")
  }
  if length == 0 {
    return KeepAlive
  }
  let body = read_exact_bytes(
    self.tcp,
    length,
    limit,
    "peer message body read failed",
  )
  let frame : Array[Byte] = []
  for b in len_bytes {
    frame.push(b)
  }
  for b in body {
    frame.push(b)
  }
  let (msg, _) = PeerMessage::decode(Bytes::from_array(frame[:]))
  match msg {
    Extended(ext_id, payload) if ext_id.to_int() == 0 => {
      let hs = parse_extended_handshake(payload)
      self.remote_extended = Some(hs)
      msg
    }
    _ => msg
  }
}

///|
/// Reads messages until the remote extended handshake arrives.
pub async fn PeerSession::wait_extended_handshake(
  self : PeerSession,
  timeout_ms? : Int32,
) -> ExtendedHandshake raise @common.BtError {
  match self.remote_extended {
    Some(hs) => return hs
    None => ()
  }
  if !self.remote_supports_extension() {
    raise @common.BtError::Protocol("peer does not support BEP 10 extensions")
  }
  for _ in 0..<32 {
    let msg = self.read_message(timeout_ms?)
    match msg {
      Extended(ext_id, payload) if ext_id.to_int() == 0 => {
        let hs = parse_extended_handshake(payload)
        self.remote_extended = Some(hs)
        return hs
      }
      _ => ()
    }
  }
  raise @common.BtError::Protocol(
    "peer sent too many messages before extended handshake",
  )
}

///|
/// Downloads the raw info dictionary using BEP 9 `ut_metadata` (pipelining
/// all metadata pieces).
pub async fn PeerSession::fetch_metadata(
  self : PeerSession,
  timeout_ms? : Int32,
) -> Bytes raise @common.BtError {
  let hs = self.wait_extended_handshake(timeout_ms?)
  let remote_id = match hs.ut_metadata_id() {
    Some(id) if id.to_int() != 0 => id
    _ => raise @common.BtError::Protocol("peer does not support ut_metadata")
  }
  let total_size = match hs.metadata_size {
    Some(size) if size > 0 && size <= 32 * 1024 * 1024 => size
    _ =>
      raise @common.BtError::Protocol("peer advertised invalid metadata size")
  }
  let piece_count = (total_size + METADATA_PIECE_SIZE - 1) / METADATA_PIECE_SIZE
  let buffer = FixedArray::make(total_size, b"\x00"[0])
  let got = FixedArray::make(piece_count, false)
  let mut received = 0
  for piece in 0..<piece_count {
    let payload = encode_metadata_message(Request(piece))
    self.send(Extended((1).to_int().to_byte(), payload))
  }
  while received < piece_count {
    let msg = self.read_message(timeout_ms?)
    match msg {
      Extended(ext_id, payload) if ext_id == remote_id =>
        match parse_metadata_message(payload) {
          Data(piece, remote_total, data) => {
            if remote_total != total_size {
              raise @common.BtError::Protocol("ut_metadata total size mismatch")
            }
            if piece < 0 || piece >= piece_count {
              raise @common.BtError::Protocol("ut_metadata piece out of range")
            }
            if got[piece] {
              continue
            }
            let offset = piece * METADATA_PIECE_SIZE
            let expected = if offset + METADATA_PIECE_SIZE <= total_size {
              METADATA_PIECE_SIZE
            } else {
              total_size - offset
            }
            if data.length() != expected {
              raise @common.BtError::Protocol(
                "ut_metadata piece has wrong length",
              )
            }
            for i in 0..<expected {
              buffer[offset + i] = data[i]
            }
            got[piece] = true
            received += 1
          }
          Reject(_) =>
            raise @common.BtError::Protocol("peer rejected ut_metadata request")
          Request(_) => ()
        }
      _ => ()
    }
  }
  Bytes::from_array(buffer[:])
}
