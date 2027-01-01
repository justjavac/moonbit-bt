///|
/// BitTorrent v2 Merkle tree block size (16 KiB).
pub const V2_BLOCK_SIZE : Int32 = 16384

///|
/// A 32-byte all-zero hash used to pad Merkle trees.
pub fn zero_hash_32() -> Bytes {
  Bytes::make(32, '\u0000'.to_int().to_byte())
}

///|
fn concat_two(a : Bytes, b : Bytes) -> Bytes {
  let out : Array[Byte] = []
  for byte in a {
    out.push(byte)
  }
  for byte in b {
    out.push(byte)
  }
  Bytes::from_array(out)
}

///|
fn hash_pair(a : Bytes, b : Bytes) -> Bytes {
  @sha256.sum256(concat_two(a, b)[:])
}

///|
fn next_power_of_two(n : Int32) -> Int32 {
  let mut p = 1
  while p < n {
    p = p << 1
  }
  p
}

///|
/// Computes the zero-subtree hash at `height` levels above the leaves.
/// At height 0 this is 32 zero bytes.
pub fn zero_subtree_hash(height : Int32) -> Bytes {
  let mut current = zero_hash_32()
  for _ in 0..<height {
    current = hash_pair(current, current)
  }
  current
}

///|
/// Computes the root of a Merkle tree from leaf hashes (for example SHA-256
/// hashes of 16 KiB blocks). Missing leaves up to the next power of two are
/// the all-zero hash, as required by BEP 52.
pub fn merkle_root_from_leaf_hashes(leaves : Array[Bytes]) -> Bytes? {
  if leaves.length() == 0 {
    return None
  }
  let width = next_power_of_two(leaves.length())
  let mut level : Array[Bytes] = []
  for leaf in leaves {
    level.push(leaf)
  }
  let zero = zero_hash_32()
  while level.length() < width {
    level.push(zero)
  }
  while level.length() > 1 {
    let next : Array[Bytes] = []
    let mut i = 0
    while i < level.length() {
      next.push(hash_pair(level[i], level[i + 1]))
      i += 2
    }
    level = next
  }
  Some(level[0])
}

///|
/// Computes the BEP 52 pieces root (Merkle root over 16 KiB block hashes of a
/// file). Returns `None` for an empty file.
pub fn merkle_root_from_data(data : Bytes, block_size? : Int32) -> Bytes? {
  if data.length() == 0 {
    return None
  }
  let block = match block_size {
    Some(v) => v
    None => V2_BLOCK_SIZE
  }
  let leaves : Array[Bytes] = []
  let mut offset = 0
  while offset < data.length() {
    let end = if offset + block < data.length() {
      offset + block
    } else {
      data.length()
    }
    leaves.push(@sha256.sum256(data[offset:end]))
    offset = end
  }
  merkle_root_from_leaf_hashes(leaves)
}

///|
/// Reconstructs the pieces root from piece-layer hashes. `piece_length` must
/// be a power of two multiple of 16 KiB. Missing nodes beyond the end of the
/// file are zero-subtree hashes at the piece-layer height.
pub fn merkle_root_from_piece_layer(
  piece_hashes : Array[Bytes],
  piece_length : Int32,
) -> Bytes? {
  if piece_hashes.length() == 0 {
    return None
  }
  let mut height = 0
  let mut block = V2_BLOCK_SIZE
  while block < piece_length && height < 30 {
    block = block << 1
    height += 1
  }
  if block != piece_length {
    return None
  }
  let width = next_power_of_two(piece_hashes.length())
  let mut level : Array[Bytes] = []
  for h in piece_hashes {
    level.push(h)
  }
  let zero_node = zero_subtree_hash(height)
  while level.length() < width {
    level.push(zero_node)
  }
  while level.length() > 1 {
    let next : Array[Bytes] = []
    let mut i = 0
    while i < level.length() {
      next.push(hash_pair(level[i], level[i + 1]))
      i += 2
    }
    level = next
    height += 1
  }
  Some(level[0])
}

///|
/// Computes the hash of one piece at the BEP 52 piece layer: the 16 KiB block
/// hashes of `piece_data` padded with zero leaf hashes up to `piece_length`,
/// then combined to a single node. Requires `piece_length` to be a power of
/// two multiple of 16 KiB.
pub fn merkle_piece_hash(piece_data : Bytes, piece_length : Int32) -> Bytes? {
  if piece_length < V2_BLOCK_SIZE || (piece_length & (piece_length - 1)) != 0 {
    return None
  }
  if piece_length % V2_BLOCK_SIZE != 0 {
    return None
  }
  if piece_data.length() == 0 {
    return None
  }
  let leaves : Array[Bytes] = []
  let mut offset = 0
  while offset < piece_length {
    if offset < piece_data.length() {
      let end = if offset + V2_BLOCK_SIZE < piece_data.length() {
        offset + V2_BLOCK_SIZE
      } else {
        piece_data.length()
      }
      leaves.push(@sha256.sum256(piece_data[offset:end]))
      offset += V2_BLOCK_SIZE
    } else {
      leaves.push(zero_hash_32())
      offset += V2_BLOCK_SIZE
    }
  }
  // Combine all leaves to a single node without any further padding.
  let mut level = leaves
  while level.length() > 1 {
    let next : Array[Bytes] = []
    let mut i = 0
    while i < level.length() {
      next.push(hash_pair(level[i], level[i + 1]))
      i += 2
    }
    level = next
  }
  Some(level[0])
}

///|
/// Splits a concatenated piece-layer byte string into 32-byte SHA-256 hashes.
pub fn split_piece_layer_hashes(data : Bytes) -> Array[Bytes]? {
  if data.length() % 32 != 0 {
    return None
  }
  let out : Array[Bytes] = []
  let count = data.length() / 32
  for i in 0..<count {
    out.push(data[i * 32:i * 32 + 32].to_owned())
  }
  Some(out)
}
