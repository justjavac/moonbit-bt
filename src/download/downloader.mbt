///|
pub(all) struct DownloadConfig {
  output_dir : String
  port : UInt16
  peer_id : Bytes?
  timeout_ms : Int32
  enable_dht : Bool
  bootstrap : Array[String]
  trackers : Array[String]
  max_peer_rounds : Int32
}

///|
pub fn DownloadConfig::new(output_dir : String) -> DownloadConfig {
  {
    output_dir,
    port: (6881).to_uint16(),
    peer_id: None,
    timeout_ms: 8000,
    enable_dht: false,
    bootstrap: [],
    trackers: [],
    max_peer_rounds: 3,
  }
}

///|
#derive(Eq, Debug)
pub(all) struct DownloadStats {
  downloaded_bytes : Int64
  pieces_total : Int32
  pieces_done : Int32
  peers_used : Int32
  complete : Bool
}

///|
priv struct RemotePeerState {
  mut have : @peer.Bitfield
  mut got_bitfield : Bool
  mut choked : Bool
}

///|
/// Downloads a torrent into files under `config.output_dir`.
pub(all) struct Downloader {
  torrent : @metainfo.Torrent
  config : DownloadConfig
  peer_id : Bytes
  storage : Storage
  have : @peer.Bitfield
  mut downloaded_bytes : Int64
  mut peers_used : Int32
}

///|
pub async fn Downloader::new(
  torrent : @metainfo.Torrent,
  config : DownloadConfig,
) -> Downloader raise @common.BtError {
  let peer_id = match config.peer_id {
    Some(p) if p.length() == 20 => p
    _ => @peer.generate_peer_id()
  }
  let storage = Storage::open(config.output_dir, torrent)
  {
    torrent,
    config,
    peer_id,
    storage,
    have: @peer.Bitfield::new(torrent.piece_count),
    downloaded_bytes: 0L,
    peers_used: 0,
  }
}

///|
/// Collects peer addresses from trackers and, if enabled, the DHT.
pub async fn Downloader::gather_peers(
  self : Downloader,
) -> Array[String] noraise {
  let out : Array[String] = []
  let info_hash = match self.torrent.handshake_info_hash() {
    Some(h) => h
    None => return out
  }
  let urls : Array[String] = []
  if self.config.trackers.length() > 0 {
    for url in self.config.trackers {
      urls.push(url)
    }
  } else {
    for url in self.torrent.tracker_urls() {
      urls.push(url)
    }
  }
  if self.config.port != (0).to_uint16() {
    let req = @tracker.AnnounceRequest::new(
      info_hash,
      self.peer_id,
      self.config.port,
      self.torrent.total_length - self.downloaded_bytes,
    )
    for url in urls {
      match try_tracker_announce(url, req, self.config.timeout_ms) {
        Some(resp) =>
          for peer in resp.peers {
            let addr = peer.to_string()
            if !out.contains(addr) {
              out.push(addr)
            }
          }
        None => ()
      }
    }
  }
  if self.config.enable_dht && self.config.bootstrap.length() > 0 {
    let cfg : @dht.DhtConfig = {
      bootstrap: self.config.bootstrap.copy(),
      node_id: None,
      port: self.config.port,
      timeout_ms: self.config.timeout_ms,
    }
    let client = @dht.DhtClient::new(cfg)
    let result = client.get_peers(info_hash)
    for peer in result.peers {
      let addr = peer.to_string()
      if !out.contains(addr) {
        out.push(addr)
      }
    }
  }
  out
}

///|
async fn try_tracker_announce(
  url : String,
  req : @tracker.AnnounceRequest,
  timeout_ms : Int32,
) -> @tracker.AnnounceResponse? noraise {
  try @tracker.announce(url, req, timeout_ms~) catch {
    _ => None
  } noraise {
    resp => Some(resp)
  }
}

///|
fn Downloader::absorb_remote_message(
  self : Downloader,
  state : RemotePeerState,
  msg : @peer.PeerMessage,
) -> Unit raise @common.BtError {
  match msg {
    @peer.PeerMessage::Bitfield(data) => {
      let bf = @peer.Bitfield::from_bytes(data, self.torrent.piece_count)
      state.have = bf
      state.got_bitfield = true
    }
    @peer.PeerMessage::Have(index) =>
      if index >= 0 && index < self.torrent.piece_count {
        state.have.set(index)
        state.got_bitfield = true
      }
    @peer.PeerMessage::Choke => state.choked = true
    @peer.PeerMessage::Unchoke => state.choked = false
    _ => ()
  }
}

///|
async fn Downloader::fetch_piece_from_session(
  self : Downloader,
  session : @peer.PeerSession,
  state : RemotePeerState,
  piece_index : Int32,
) -> Bytes raise @common.BtError {
  let piece_size = self.torrent.piece_size(piece_index).to_int()
  if piece_size <= 0 {
    raise @common.BtError::Peer("invalid piece size")
  }
  let block_size = @peer.BLOCK_SIZE.to_int()
  let block_count = (piece_size + block_size - 1) / block_size
  let buffer = FixedArray::make(piece_size, b"\x00"[0])
  let received = FixedArray::make(block_count, false)
  let mut begin = 0
  while begin < piece_size {
    let len = if begin + block_size < piece_size {
      block_size
    } else {
      piece_size - begin
    }
    session.send(@peer.PeerMessage::Request(piece_index, begin, len))
    begin += block_size
  }
  let mut got = 0
  let timeout = self.config.timeout_ms
  while got < block_count {
    let msg = session.read_message(timeout_ms=timeout)
    match msg {
      @peer.PeerMessage::Piece(index, offset, block) => {
        if index != piece_index {
          continue
        }
        if offset < 0 || offset >= piece_size || offset % block_size != 0 {
          raise @common.BtError::Protocol("invalid piece block offset")
        }
        let block_index = offset / block_size
        if block_index >= block_count {
          raise @common.BtError::Protocol("piece block index out of range")
        }
        let expected_len = if offset + block_size < piece_size {
          block_size
        } else {
          piece_size - offset
        }
        if block.length() != expected_len {
          raise @common.BtError::Protocol("piece block has wrong length")
        }
        if !received[block_index] {
          for i in 0..<block.length() {
            buffer[offset + i] = block[i]
          }
          received[block_index] = true
          got += 1
        }
      }
      @peer.PeerMessage::Reject(index, _, _) if index == piece_index =>
        raise @common.BtError::Peer("piece request rejected by peer")
      @peer.PeerMessage::Choke => {
        state.choked = true
        raise @common.BtError::Peer("peer choked during piece download")
      }
      @peer.PeerMessage::Interested => ()
      _ => self.absorb_remote_message(state, msg)
    }
  }
  Bytes::from_array(buffer[:])
}

///|
async fn Downloader::download_from_peer(
  self : Downloader,
  addr : String,
) -> Unit raise @common.BtError {
  let info_hash = match self.torrent.handshake_info_hash() {
    Some(h) => h
    None => raise @common.BtError::Peer("torrent has no handshake info hash")
  }
  let session = @peer.PeerSession::connect(
    addr,
    info_hash,
    self.peer_id,
    timeout_ms=self.config.timeout_ms,
  )
  defer session.close()
  let state : RemotePeerState = {
    have: @peer.Bitfield::new(self.torrent.piece_count),
    got_bitfield: false,
    choked: true,
  }
  session.send(@peer.PeerMessage::Interested)
  let mut waited = 0
  while state.choked && waited < 128 {
    let msg = session.read_message(timeout_ms=self.config.timeout_ms)
    self.absorb_remote_message(state, msg)
    waited += 1
  }
  if state.choked {
    raise @common.BtError::Timeout("peer did not unchoke us")
  }
  let mut progress = true
  while progress && !self.have.has_all() {
    progress = false
    for piece_index in 0..<self.torrent.piece_count {
      if self.have.get(piece_index) {
        continue
      }
      if state.got_bitfield && !state.have.get(piece_index) {
        continue
      }
      if state.choked {
        raise @common.BtError::Peer("peer choked")
      }
      let data = self.fetch_piece_from_session(session, state, piece_index)
      if !self.torrent.verify_piece(piece_index, data) {
        raise @common.BtError::Protocol(
          "piece \{piece_index} failed hash verification",
        )
      }
      self.storage.write_piece(piece_index, data)
      self.have.set(piece_index)
      self.downloaded_bytes += data.length().to_int64()
      progress = true
      session.send(@peer.PeerMessage::Have(piece_index)) catch {
        _ => ()
      }
    }
  }
  session.send(@peer.PeerMessage::NotInterested) catch {
    _ => ()
  }
}

///|
/// Downloads all missing pieces using the given peer addresses.
pub async fn Downloader::download_from_peers(
  self : Downloader,
  peers : Array[String],
) -> DownloadStats noraise {
  let mut round = 0
  while round < self.config.max_peer_rounds && !self.have.has_all() {
    round += 1
    let mut progress = false
    for addr in peers {
      if self.have.has_all() {
        break
      }
      self.peers_used += 1
      let before = self.downloaded_bytes
      self.download_from_peer(addr) catch {
        _ => ()
      }
      if self.downloaded_bytes > before {
        progress = true
      }
    }
    if !progress {
      break
    }
  }
  let stats = {
    downloaded_bytes: self.downloaded_bytes,
    pieces_total: self.torrent.piece_count,
    pieces_done: self.have.count(),
    peers_used: self.peers_used,
    complete: self.have.has_all(),
  }
  stats
}

///|
/// Downloads a parsed torrent. Additional peers are discovered from trackers
/// and (when enabled) the DHT and merged with `peers`.
pub async fn download(
  torrent : @metainfo.Torrent,
  peers : Array[String],
  config : DownloadConfig,
) -> DownloadStats raise @common.BtError {
  let downloader = Downloader::new(torrent, config)
  let all_peers : Array[String] = []
  for p in peers {
    if !all_peers.contains(p) {
      all_peers.push(p)
    }
  }
  let gathered = downloader.gather_peers()
  for p in gathered {
    if !all_peers.contains(p) {
      all_peers.push(p)
    }
  }
  let stats = downloader.download_from_peers(all_peers)
  downloader.storage.close()
  stats
}

///|
/// Parses a .torrent file and downloads it.
pub async fn download_torrent(
  torrent_bytes : Bytes,
  config : DownloadConfig,
) -> DownloadStats raise @common.BtError {
  let torrent = @metainfo.Torrent::parse(torrent_bytes)
  download(torrent, [], config)
}
