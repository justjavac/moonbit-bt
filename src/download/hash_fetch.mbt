///|
fn next_power_of_two_i32(n : Int32) -> Int32 {
  let mut p = 1
  while p < n {
    p = p << 1
  }
  p
}

///|
fn log2_power_of_two(n : Int32) -> Int32 {
  let mut p = n
  let mut bits = 0
  while p > 1 {
    p = p >> 1
    bits += 1
  }
  bits
}

///|
fn sha256_pair(a : Bytes, b : Bytes) -> Bytes {
  let arr : Array[Byte] = []
  for x in a {
    arr.push(x)
  }
  for x in b {
    arr.push(x)
  }
  @sha256.sum256(Bytes::from_array(arr[:])[:])
}

///|
/// Verifies a chunk of piece-layer hashes against a file's `pieces root`,
/// using the BEP 52 uncle proof hashes.
fn verify_merkle_chunk(
  root : Bytes,
  chunk : Array[Bytes],
  proofs : Array[Bytes],
  index : Int32,
) -> Bool {
  if chunk.length() == 0 {
    return false
  }
  let mut level = chunk.copy()
  while level.length() > 1 {
    let next : Array[Bytes] = []
    let mut i = 0
    while i < level.length() {
      next.push(sha256_pair(level[i], level[i + 1]))
      i += 2
    }
    level = next
  }
  let mut cur = level[0]
  let mut node_index = index / chunk.length()
  for proof in proofs {
    if proof.length() != 32 {
      return false
    }
    cur = if node_index % 2 == 0 {
      sha256_pair(cur, proof)
    } else {
      sha256_pair(proof, cur)
    }
    node_index = node_index / 2
  }
  cur.equal(root)
}

///|
/// Fetches all piece-layer hashes of one v2 file from a peer using BEP 52
/// `hash request` / `hashes` messages and verifies them against `root`.
pub async fn fetch_piece_layer_from_session(
  session : @peer.PeerSession,
  root : Bytes,
  file_length : Int64,
  piece_length : Int32,
  timeout_ms : Int32,
) -> Bytes raise @common.BtError {
  if root.length() != 32 {
    raise @common.BtError::Protocol("v2 pieces root must be 32 bytes")
  }
  if file_length <= piece_length.to_int64() {
    raise @common.BtError::Protocol(
      "piece layer only exists for files larger than one piece",
    )
  }
  if piece_length < 16384 || (piece_length & (piece_length - 1)) != 0 {
    raise @common.BtError::Protocol("invalid v2 piece length")
  }
  let pl = piece_length.to_int64()
  let n_pieces = ((file_length + pl - 1L) / pl).to_int()
  let width = next_power_of_two_i32(n_pieces)
  let depth = log2_power_of_two(width)
  let base_layer = log2_power_of_two(piece_length / 16384)
  let chunk_len = if width <= 512 { width } else { 512 }
  let log_chunk = log2_power_of_two(chunk_len)
  let proof_layers = depth - 1
  let layer : Array[Byte] = []
  let mut index = 0
  while index < n_pieces {
    let actual = if index + chunk_len <= n_pieces {
      chunk_len
    } else {
      n_pieces - index
    }
    session.send(
      @peer.PeerMessage::HashRequest(
        root, base_layer, index, chunk_len, proof_layers,
      ),
    )
    let mut done = false
    while !done {
      let msg = session.read_message(timeout_ms~)
      match msg {
        @peer.PeerMessage::Hashes(r, b, i, l, _, hashes) =>
          if r.equal(root) && b == base_layer && i == index && l == chunk_len {
            let expected_proofs = depth - log_chunk
            let expected_len = (chunk_len + expected_proofs) * 32
            if hashes.length() != expected_len {
              raise @common.BtError::Protocol("hashes message has wrong length")
            }
            let chunk : Array[Bytes] = []
            for k in 0..<chunk_len {
              chunk.push(hashes[k * 32:k * 32 + 32].to_owned())
            }
            let proofs : Array[Bytes] = []
            for k in 0..<expected_proofs {
              let offset = (chunk_len + k) * 32
              proofs.push(hashes[offset:offset + 32].to_owned())
            }
            if !verify_merkle_chunk(root, chunk, proofs, index) {
              raise @common.BtError::Protocol(
                "hashes message failed merkle proof verification",
              )
            }
            for k in 0..<actual {
              for byte in chunk[k] {
                layer.push(byte)
              }
            }
            done = true
          }
        @peer.PeerMessage::HashReject(r, _, _, _, _) =>
          if r.equal(root) {
            raise @common.BtError::NotFound("peer rejected hash request")
          }
        _ => ()
      }
    }
    index += chunk_len
  }
  Bytes::from_array(layer[:])
}

///|
/// Ensures all piece layers needed by a v2 torrent are available, fetching
/// missing ones from `peers` via BEP 52 hash requests. Returns true when every
/// large file has a verified piece layer.
pub async fn ensure_v2_piece_layers(
  torrent : @metainfo.Torrent,
  peers : Array[String],
  peer_id : Bytes,
  timeout_ms : Int32,
) -> Bool noraise {
  if !(torrent.piece_layer is @metainfo.V2) {
    return true
  }
  let info_hash = match torrent.handshake_info_hash() {
    Some(h) => h
    None => return false
  }
  let mut ok = true
  for file in torrent.files {
    if file.length <= torrent.piece_length.to_int64() {
      continue
    }
    let root = match file.pieces_root {
      Some(r) => r
      None => continue
    }
    match torrent.get_piece_layer(root) {
      Some(_) => continue
      None => ()
    }
    let mut fetched = false
    for addr in peers {
      if fetched {
        break
      }
      let session = @peer.PeerSession::connect(
        addr,
        info_hash,
        peer_id,
        timeout_ms~,
      ) catch {
        _ => continue
      }
      let result : Bytes? = try
        fetch_piece_layer_from_session(
          session,
          root,
          file.length,
          torrent.piece_length,
          timeout_ms,
        )
      catch {
        _ => None
      } noraise {
        layer => Some(layer)
      }
      session.close()
      match result {
        Some(layer) => {
          torrent.set_piece_layer(root, layer)
          fetched = true
        }
        None => ()
      }
    }
    if !fetched {
      ok = false
    }
  }
  ok
}
