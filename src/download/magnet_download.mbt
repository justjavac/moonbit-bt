///|
/// Collects initial peer addresses for a magnet link from its `x.pe` entries,
/// trackers and (when enabled) the DHT.
async fn gather_magnet_peers(
  magnet : @metainfo.Magnet,
  info_hash20 : Bytes,
  peer_id : Bytes,
  config : DownloadConfig,
) -> Array[String] noraise {
  let peers : Array[String] = []
  for p in magnet.peers {
    if !peers.contains(p) {
      peers.push(p)
    }
  }
  let urls : Array[String] = []
  if config.trackers.length() > 0 {
    for url in config.trackers {
      urls.push(url)
    }
  } else {
    for url in magnet.trackers {
      urls.push(url)
    }
  }
  if config.port != (0).to_uint16() {
    let left = match magnet.exact_length {
      Some(len) => len
      None => 0L
    }
    let req = @tracker.AnnounceRequest::new(
      info_hash20,
      peer_id,
      config.port,
      left,
    )
    for url in urls {
      let resp : @tracker.AnnounceResponse? = try
        @tracker.announce(url, req, timeout_ms=config.timeout_ms)
      catch {
        _ => None
      } noraise {
        value => Some(value)
      }
      match resp {
        Some(r) =>
          for peer in r.peers {
            let addr = peer.to_string()
            if !peers.contains(addr) {
              peers.push(addr)
            }
          }
        None => ()
      }
    }
  }
  if config.enable_dht && config.bootstrap.length() > 0 {
    let cfg : @dht.DhtConfig = {
      bootstrap: config.bootstrap.copy(),
      node_id: None,
      port: config.port,
      timeout_ms: config.timeout_ms,
    }
    let client = @dht.DhtClient::new(cfg)
    let result = client.get_peers(info_hash20)
    for peer in result.peers {
      let addr = peer.to_string()
      if !peers.contains(addr) {
        peers.push(addr)
      }
    }
  }
  peers
}

///|
/// Matches metadata bytes fetched through BEP 9 against the magnet hashes.
fn metadata_matches_magnet(magnet : @metainfo.Magnet, raw_info : Bytes) -> Bool {
  match magnet.info_hash_v1 {
    Some(expected) =>
      if !@sha1.sum(raw_info[:]).equal(expected) {
        return false
      }
    None => ()
  }
  match magnet.info_hash_v2 {
    Some(expected) =>
      if !@sha256.sum256(raw_info[:]).equal(expected) {
        return false
      }
    None => ()
  }
  true
}

///|
/// Downloads a torrent from a magnet URI: discovers peers via x.pe, trackers
/// and DHT, fetches the info dictionary with BEP 9 ut_metadata, verifies it
/// against the magnet info hash(es), fetches missing v2 piece layers via BEP 52
/// hash requests, then downloads all pieces (including v2-only torrents).
pub async fn download_magnet(
  uri : String,
  config : DownloadConfig,
) -> DownloadStats raise @common.BtError {
  let magnet = @metainfo.Magnet::parse(uri)
  let info_hash20 = match magnet.info_hash_v1 {
    Some(v1) => v1
    None =>
      match magnet.info_hash_v2 {
        Some(v2) if v2.length() == 32 => v2[0:20].to_owned()
        _ =>
          raise @common.BtError::InvalidMagnet(
            "magnet link has no usable info hash",
          )
      }
  }
  let peer_id = match config.peer_id {
    Some(p) if p.length() == 20 => p
    _ => @peer.generate_peer_id()
  }
  let peers = gather_magnet_peers(magnet, info_hash20, peer_id, config)
  if peers.length() == 0 {
    raise @common.BtError::NotFound("no peers found for magnet link")
  }
  let mut torrent_opt : @metainfo.Torrent? = None
  for addr in peers {
    let raw_opt : Bytes? = try {
      let session = @peer.PeerSession::connect(
        addr,
        info_hash20,
        peer_id,
        timeout_ms=config.timeout_ms,
      )
      let fetched = session.fetch_metadata(timeout_ms=config.timeout_ms)
      session.close()
      Some(fetched)
    } catch {
      _ => None
    } noraise {
      data => data
    }
    match raw_opt {
      Some(raw_info) => {
        if !metadata_matches_magnet(magnet, raw_info) {
          continue
        }
        let parsed : @metainfo.Torrent? = try
          Some(@metainfo.from_info_bytes(raw_info))
        catch {
          _ => None
        } noraise {
          t => t
        }
        match parsed {
          Some(t) => {
            torrent_opt = Some(t)
            break
          }
          None => ()
        }
      }
      None => ()
    }
  }
  let torrent = match torrent_opt {
    Some(t) => t
    None =>
      raise @common.BtError::NotFound(
        "failed to fetch verified metadata from magnet peers",
      )
  }
  if torrent.piece_layer is @metainfo.V2 {
    let all_layers = ensure_v2_piece_layers(
      torrent,
      peers,
      peer_id,
      config.timeout_ms,
    )
    if !all_layers {
      raise @common.BtError::NotFound(
        "failed to fetch v2 piece layers from peers",
      )
    }
  }
  let config2 = if config.trackers.length() == 0 && magnet.trackers.length() > 0 {
    { ..config, trackers: magnet.trackers.copy(), }
  } else {
    config
  }
  download(torrent, peers, config2)
}
