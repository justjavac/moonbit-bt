///|
/// The piece layer used for downloading. Hybrid torrents can be downloaded
/// through their v1 layer when available.
#derive(Eq, Debug)
pub(all) enum PieceLayer {
  V1
  V2
}

///|
/// One file described by a torrent.
#derive(Eq, Debug)
pub(all) struct FileEntry {
  /// Relative path components from the download root.
  path : Array[String]
  length : Int64
  /// Flat byte offset for the v1 file layout.
  offset_v1 : Int64
  /// First global piece index in the v2 piece address space (-1 for v1-only).
  start_piece : Int32
  /// BEP 52 pieces root for v2/hybrid files.
  pieces_root : Bytes?
}

///|
/// Parsed torrent metadata.
#derive(Eq, Debug)
pub(all) struct Torrent {
  name : String
  piece_length : Int32
  raw_info : Bytes
  info_hash_v1 : Bytes?
  info_hash_v2 : Bytes?
  meta_version : Int32
  piece_layer : PieceLayer
  /// Tracker tiers. The first tier is the primary `announce` tracker when
  /// present; duplicates are removed.
  trackers : Array[Array[String]]
  web_seeds : Array[String]
  files : Array[FileEntry]
  total_length : Int64
  piece_count : Int32
  piece_hashes_v1 : Array[Bytes]
  /// Raw BEP 52 `piece layers` entries: pieces root -> concatenated hashes.
  piece_layers : Array[(Bytes, Bytes)]
  comment : String?
  created_by : String?
  creation_date : Int64?
}

///|
fn is_piece_length_valid_v2(length : Int32) -> Bool {
  length >= 16384 && (length & (length - 1)) == 0
}

///|
fn validate_path_component(component : String) -> Unit raise @common.BtError {
  if component.length() == 0 || component == "." || component == ".." {
    raise @common.BtError::InvalidTorrent("invalid empty or dot path component")
  }
  if component.contains("/") || component.contains("\\") {
    raise @common.BtError::InvalidTorrent(
      "path component contains a path separator: \{component}",
    )
  }
  for ch in component {
    if ch.to_int() == 0 {
      raise @common.BtError::InvalidTorrent("path component contains NUL")
    }
  }
}

///|
fn decode_utf8_opt(bytes : Bytes) -> String? {
  Some(@utf8.decode(bytes[:])) catch {
    _ => None
  }
}

///|
fn decode_utf8(bytes : Bytes, what : String) -> String raise @common.BtError {
  @utf8.decode(bytes[:]) catch {
    _ => raise @common.BtError::InvalidTorrent("\{what} is not valid UTF-8")
  }
}

///|
/// Validates and returns a clone of a safe relative path.
pub fn validate_torrent_path(
  path : Array[String],
) -> Array[String] raise @common.BtError {
  if path.length() == 0 {
    raise @common.BtError::InvalidTorrent("empty file path")
  }
  for part in path {
    validate_path_component(part)
  }
  path.copy()
}

///|
fn path_to_string(path : Array[String]) -> String {
  path.join("/")
}

///|
pub fn FileEntry::path_string(self : FileEntry) -> String {
  path_to_string(self.path)
}

///|
fn store_piece_layers(
  entries : Array[(Bytes, @bencode.BValue)],
) -> Array[(Bytes, Bytes)] raise @common.BtError {
  let out : Array[(Bytes, Bytes)] = []
  for entry in entries {
    match entry.1 {
      @bencode.Bytes(data) => {
        if data.length() % 32 != 0 {
          raise @common.BtError::InvalidTorrent(
            "piece layers value length is not a multiple of 32",
          )
        }
        out.push((entry.0, data))
      }
      _ =>
        raise @common.BtError::InvalidTorrent(
          "piece layers values must be byte strings",
        )
    }
  }
  out
}

///|
fn find_piece_layer(
  piece_layers : Array[(Bytes, Bytes)],
  root : Bytes,
) -> Bytes? {
  for layer in piece_layers {
    if layer.0.equal(root) {
      return Some(layer.1)
    }
  }
  None
}

///|
fn parse_v1_files(
  info : Array[(Bytes, @bencode.BValue)],
  name : String,
  len : Int64?,
) -> (Array[FileEntry], Int64) raise @common.BtError {
  let files : Array[FileEntry] = []
  let mut total = 0L
  match len {
    Some(file_len) => {
      if file_len < 0L {
        raise @common.BtError::InvalidTorrent("negative single-file length")
      }
      let path = validate_torrent_path([name])
      files.push({
        path,
        length: file_len,
        offset_v1: 0L,
        start_piece: -1,
        pieces_root: None,
      })
      total = file_len
    }
    None =>
      match @bencode.dict_get_list(info, "files") {
        Some(items) => {
          if items.length() == 0 {
            raise @common.BtError::InvalidTorrent("files list is empty")
          }
          for item in items {
            let file_dict = match item {
              @bencode.Dict(d) => d
              _ =>
                raise @common.BtError::InvalidTorrent(
                  "files entry must be a dictionary",
                )
            }
            let file_len = match @bencode.dict_get_int(file_dict, "length") {
              Some(v) if v >= 0L => v
              _ =>
                raise @common.BtError::InvalidTorrent(
                  "file entry missing non-negative length",
                )
            }
            let parts = match @bencode.dict_get_list(file_dict, "path") {
              Some(list) => {
                let out : Array[String] = []
                for part in list {
                  match part {
                    @bencode.Bytes(b) => out.push(decode_utf8(b, "file path"))
                    _ =>
                      raise @common.BtError::InvalidTorrent(
                        "file path entries must be strings",
                      )
                  }
                }
                out
              }
              None =>
                raise @common.BtError::InvalidTorrent(
                  "file entry missing path list",
                )
            }
            let full_path = validate_torrent_path([name] + parts)
            files.push({
              path: full_path,
              length: file_len,
              offset_v1: total,
              start_piece: -1,
              pieces_root: None,
            })
            total += file_len
          }
        }
        None =>
          raise @common.BtError::InvalidTorrent(
            "info dictionary must contain length or files",
          )
      }
  }
  // Reject duplicate paths.
  for i in 0..<files.length() {
    for j in (i + 1)..<files.length() {
      if files[i].path == files[j].path {
        raise @common.BtError::InvalidTorrent(
          "duplicate file path: \{files[i].path_string()}",
        )
      }
    }
  }
  (files, total)
}

///|
fn parse_v2_tree_node(
  entries : Array[(Bytes, @bencode.BValue)],
  prefix : Array[String],
  files : Array[FileEntry],
  piece_length : Int32,
  start_piece : Int32,
) -> Int32 raise @common.BtError {
  let mut next_piece = start_piece
  match @bencode.dict_get_dict(entries, "") {
    Some(meta) => {
      if prefix.length() == 0 {
        raise @common.BtError::InvalidTorrent(
          "v2 file tree root cannot be a file",
        )
      }
      if entries.length() != 1 {
        raise @common.BtError::InvalidTorrent(
          "v2 file tree file entry must not have sibling entries",
        )
      }
      let length = match @bencode.dict_get_int(meta, "length") {
        Some(v) if v >= 0L => v
        _ =>
          raise @common.BtError::InvalidTorrent(
            "v2 file entry missing non-negative length",
          )
      }
      let pieces_root : Bytes? = if length > 0L {
        match @bencode.dict_get_bytes(meta, "pieces root") {
          Some(root) => {
            if root.length() != 32 {
              raise @common.BtError::InvalidTorrent(
                "v2 pieces root must be 32 bytes",
              )
            }
            Some(root)
          }
          None =>
            raise @common.BtError::InvalidTorrent(
              "non-empty v2 file is missing pieces root",
            )
        }
      } else {
        match @bencode.dict_get_bytes(meta, "pieces root") {
          Some(root) => {
            if root.length() != 32 {
              raise @common.BtError::InvalidTorrent(
                "v2 pieces root must be 32 bytes",
              )
            }
            None
          }
          None => None
        }
      }
      let file_path = validate_torrent_path(prefix)
      let file_pieces = if length > 0L {
        ((length + piece_length.to_int64() - 1L) / piece_length.to_int64()).to_int()
      } else {
        0
      }
      files.push({
        path: file_path,
        length,
        offset_v1: 0L,
        start_piece: next_piece,
        pieces_root,
      })
      return next_piece + file_pieces
    }
    None => ()
  }
  for entry in entries {
    let key = decode_utf8(entry.0, "v2 file tree key")
    if key.contains("/") ||
      key.contains("\\") ||
      key == "." ||
      key == ".." ||
      key.length() == 0 {
      raise @common.BtError::InvalidTorrent(
        "invalid path component in v2 file tree: '\{key}'",
      )
    }
    let children = match entry.1 {
      @bencode.Dict(d) => d
      _ =>
        raise @common.BtError::InvalidTorrent(
          "v2 file tree entry must be a dictionary",
        )
    }
    next_piece = parse_v2_tree_node(
      children,
      prefix + [key],
      files,
      piece_length,
      next_piece,
    )
  }
  next_piece
}

///|
fn parse_v2_files(
  info : Array[(Bytes, @bencode.BValue)],
  piece_length : Int32,
) -> (Array[FileEntry], Int32) raise @common.BtError {
  let tree = match @bencode.dict_get_dict(info, "file tree") {
    Some(d) => d
    None =>
      raise @common.BtError::InvalidTorrent(
        "meta version 2 torrent missing file tree",
      )
  }
  let files : Array[FileEntry] = []
  let count = parse_v2_tree_node(tree, [], files, piece_length, 0)
  if files.length() == 0 {
    raise @common.BtError::InvalidTorrent("v2 torrent has no files")
  }
  for i in 0..<files.length() {
    for j in (i + 1)..<files.length() {
      if files[i].path == files[j].path {
        raise @common.BtError::InvalidTorrent(
          "duplicate file path: \{files[i].path_string()}",
        )
      }
    }
  }
  (files, count)
}

///|
fn validate_v2_piece_layers(
  files : Array[FileEntry],
  piece_length : Int32,
  piece_layers : Array[(Bytes, Bytes)],
) -> Unit raise @common.BtError {
  for file in files {
    match file.pieces_root {
      None => ()
      Some(root) =>
        if file.length > piece_length.to_int64() {
          let stored = match find_piece_layer(piece_layers, root) {
            Some(v) => v
            None =>
              raise @common.BtError::InvalidTorrent(
                "missing v2 piece layers for file \{file.path_string()}",
              )
          }
          let hashes = match split_piece_layer_hashes(stored) {
            Some(h) => h
            None =>
              raise @common.BtError::InvalidTorrent(
                "invalid v2 piece layer hash length",
              )
          }
          let expected = ((file.length + piece_length.to_int64() - 1L) /
          piece_length.to_int64()).to_int()
          if hashes.length() != expected {
            raise @common.BtError::InvalidTorrent(
              "v2 piece layer hash count mismatch for \{file.path_string()}",
            )
          }
          match merkle_root_from_piece_layer(hashes, piece_length) {
            Some(computed) if computed.equal(root) => ()
            _ =>
              raise @common.BtError::InvalidTorrent(
                "v2 piece layer does not match pieces root for \{file.path_string()}",
              )
          }
        } else if file.length > 0L {
          // For files no larger than one piece, the pieces root is itself the
          // piece hash. A piece layer entry, if present, must contain one hash
          // equal to the root.
          match find_piece_layer(piece_layers, root) {
            Some(stored) => {
              let hashes = match split_piece_layer_hashes(stored) {
                Some(h) => h
                None =>
                  raise @common.BtError::InvalidTorrent(
                    "invalid v2 piece layer hash length",
                  )
              }
              if hashes.length() != 1 || !hashes[0].equal(root) {
                raise @common.BtError::InvalidTorrent(
                  "v2 piece layer does not match pieces root",
                )
              }
            }
            None => ()
          }
        }
    }
  }
}

///|
fn parse_trackers(
  entries : Array[(Bytes, @bencode.BValue)],
) -> Array[Array[String]] {
  let tiers : Array[Array[String]] = []
  let seen : Array[String] = []
  let add = fn(url : String, tier : Array[String]) -> Unit {
    if url.length() > 0 && !seen.contains(url) {
      seen.push(url)
      tier.push(url)
    }
  }
  let primary : Array[String] = []
  match @bencode.dict_get_string(entries, "announce") {
    Some(url) => add(url, primary)
    None => ()
  }
  if primary.length() > 0 {
    tiers.push(primary)
  }
  match @bencode.dict_get_list(entries, "announce-list") {
    Some(list) =>
      for item in list {
        match item {
          @bencode.List(urls) => {
            let tier : Array[String] = []
            for u in urls {
              match u {
                @bencode.Bytes(b) =>
                  match decode_utf8_opt(b) {
                    Some(url) => add(url, tier)
                    None => ()
                  }
                _ => ()
              }
            }
            if tier.length() > 0 {
              tiers.push(tier)
            }
          }
          _ => ()
        }
      }
    None => ()
  }
  tiers
}

///|
fn parse_web_seeds(entries : Array[(Bytes, @bencode.BValue)]) -> Array[String] {
  let out : Array[String] = []
  match @bencode.dict_get_str(entries, "url-list") {
    Some(@bencode.Bytes(b)) =>
      match decode_utf8_opt(b) {
        Some(url) => out.push(url)
        None => ()
      }
    Some(@bencode.List(items)) =>
      for item in items {
        match item {
          @bencode.Bytes(b) =>
            match decode_utf8_opt(b) {
              Some(url) => out.push(url)
              None => ()
            }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn build_torrent(
  info : Array[(Bytes, @bencode.BValue)],
  info_raw : Bytes,
  top : Array[(Bytes, @bencode.BValue)]?,
  validate_layers : Bool,
) -> Torrent raise @common.BtError {
  let name = match @bencode.dict_get_string(info, "name") {
    Some(n) => {
      validate_path_component(n)
      n
    }
    None =>
      raise @common.BtError::InvalidTorrent(
        "info dictionary missing valid name",
      )
  }
  let meta_version = match @bencode.dict_get_int(info, "meta version") {
    Some(v) => v
    None => 1L
  }
  if meta_version != 1L && meta_version != 2L {
    raise @common.BtError::InvalidTorrent(
      "unsupported meta version \{meta_version}",
    )
  }
  let piece_length = match @bencode.dict_get_int(info, "piece length") {
    Some(v) if v > 0L && v <= 2147483647L => v.to_int()
    _ =>
      raise @common.BtError::InvalidTorrent(
        "piece length must be a positive integer",
      )
  }
  if meta_version == 2L && !is_piece_length_valid_v2(piece_length) {
    raise @common.BtError::InvalidTorrent(
      "v2 piece length must be a power of two of at least 16 KiB",
    )
  }
  // v1 piece hashes
  let piece_hashes_v1 : Array[Bytes] = match
    @bencode.dict_get_bytes(info, "pieces") {
    Some(pieces) =>
      if pieces.length() % 20 != 0 {
        raise @common.BtError::InvalidTorrent(
          "v1 pieces length is not a multiple of 20",
        )
      } else {
        let out : Array[Bytes] = []
        let count = pieces.length() / 20
        for i in 0..<count {
          out.push(pieces[i * 20:i * 20 + 20].to_owned())
        }
        out
      }
    None => []
  }
  // v1 file layout
  let mut v1_files : Array[FileEntry] = []
  let mut v1_total = 0L
  if piece_hashes_v1.length() > 0 || meta_version == 1L {
    let len = @bencode.dict_get_int(info, "length")
    let (files, total) = parse_v1_files(info, name, len)
    v1_files = files
    v1_total = total
    let expected_pieces = if v1_total == 0L {
      0
    } else {
      ((v1_total + piece_length.to_int64() - 1L) / piece_length.to_int64()).to_int()
    }
    // Hybrid torrents with padding files may have a matching count; all
    // standard v1 torrents satisfy this invariant.
    if piece_hashes_v1.length() != expected_pieces {
      raise @common.BtError::InvalidTorrent(
        "v1 piece count \{piece_hashes_v1.length()} does not match expected \{expected_pieces}",
      )
    }
  }
  // v2 file tree
  let mut v2_files : Array[FileEntry] = []
  let mut v2_piece_count = 0
  if meta_version == 2L {
    let (files, count) = parse_v2_files(info, piece_length)
    v2_files = files
    v2_piece_count = count
  }
  // Top-level metadata
  let trackers = match top {
    Some(entries) => parse_trackers(entries)
    None => []
  }
  let web_seeds = match top {
    Some(entries) => parse_web_seeds(entries)
    None => []
  }
  let piece_layers = match top {
    Some(entries) =>
      match @bencode.dict_get_dict(entries, "piece layers") {
        Some(d) => store_piece_layers(d)
        None => []
      }
    None => []
  }
  if meta_version == 2L {
    if validate_layers {
      validate_v2_piece_layers(v2_files, piece_length, piece_layers)
    }
  }
  let use_v1 = piece_hashes_v1.length() > 0
  let piece_layer = if use_v1 { V1 } else { V2 }
  let files = if use_v1 { v1_files } else { v2_files }
  let total_length = if use_v1 {
    v1_total
  } else {
    let mut total = 0L
    for f in v2_files {
      total += f.length
    }
    total
  }
  let piece_count = if use_v1 {
    piece_hashes_v1.length()
  } else {
    v2_piece_count
  }
  let info_hash_v1 : Bytes? = if meta_version == 1L ||
    piece_hashes_v1.length() > 0 {
    Some(@sha1.sum(info_raw[:]))
  } else {
    None
  }
  let info_hash_v2 : Bytes? = if meta_version == 2L {
    Some(@sha256.sum256(info_raw[:]))
  } else {
    None
  }
  let comment = match top {
    Some(entries) => @bencode.dict_get_string(entries, "comment")
    None => None
  }
  let created_by = match top {
    Some(entries) => @bencode.dict_get_string(entries, "created by")
    None => None
  }
  let creation_date = match top {
    Some(entries) => @bencode.dict_get_int(entries, "creation date")
    None => None
  }
  {
    name,
    piece_length,
    raw_info: info_raw,
    info_hash_v1,
    info_hash_v2,
    meta_version: meta_version.to_int(),
    piece_layer,
    trackers,
    web_seeds,
    files,
    total_length,
    piece_count,
    piece_hashes_v1,
    piece_layers,
    comment,
    created_by,
    creation_date,
  }
}

///|
/// Parses a `.torrent` file from bytes. Preserves the exact raw `info` bytes
/// for info-hash calculation.
pub fn Torrent::parse(data : Bytes) -> Torrent raise @common.BtError {
  let (value, raw_entries) = @bencode.decode_with_top_level_raw(data)
  let entries = match value {
    @bencode.Dict(d) => d
    _ =>
      raise @common.BtError::InvalidTorrent("torrent root must be a dictionary")
  }
  let info = match @bencode.dict_get_dict(entries, "info") {
    Some(d) => d
    None =>
      raise @common.BtError::InvalidTorrent(
        "torrent is missing info dictionary",
      )
  }
  let mut info_raw : Bytes? = None
  for entry in raw_entries {
    if entry.0[:].equal(b"info"[:]) {
      info_raw = Some(entry.1)
      break
    }
  }
  let raw = match info_raw {
    Some(r) => r
    None =>
      raise @common.BtError::InvalidTorrent("torrent is missing raw info bytes")
  }
  build_torrent(info, raw, Some(entries), true)
}

///|
/// Builds torrent metadata from the raw bencoded `info` dictionary, as
/// returned by BEP 9 metadata exchange. Tracker list and piece layers are
/// empty; callers can attach trackers from a magnet link.
pub fn from_info_bytes(info_raw : Bytes) -> Torrent raise @common.BtError {
  let value = @bencode.decode(info_raw)
  let info = match value {
    @bencode.Dict(d) => d
    _ => raise @common.BtError::InvalidTorrent("info must be a dictionary")
  }
  build_torrent(info, info_raw, None, false)
}

///|
pub fn Torrent::is_v2_only(self : Torrent) -> Bool {
  self.piece_layer is V2
}

///|
pub fn Torrent::is_hybrid(self : Torrent) -> Bool {
  self.meta_version == 2 && self.info_hash_v1 is Some(_)
}

///|
pub fn Torrent::info_hash(self : Torrent) -> Bytes? {
  match self.piece_layer {
    V1 =>
      match self.info_hash_v1 {
        Some(v) => Some(v)
        None => self.info_hash_v2
      }
    V2 => self.info_hash_v2
  }
}

///|
/// The 20-byte infohash sent in the peer handshake. For v2-only torrents this
/// is the truncated SHA-256 info hash; for v1/hybrid it is the SHA-1 hash.
pub fn Torrent::handshake_info_hash(self : Torrent) -> Bytes? {
  match self.piece_layer {
    V1 => self.info_hash_v1
    V2 =>
      match self.info_hash_v2 {
        Some(h) if h.length() >= 20 => Some(h[0:20].to_owned())
        _ => None
      }
  }
}

///|
/// All tracker announce URLs flattened in tier order.
pub fn Torrent::tracker_urls(self : Torrent) -> Array[String] {
  let out : Array[String] = []
  for tier in self.trackers {
    for url in tier {
      out.push(url)
    }
  }
  out
}

///|
pub fn Torrent::add_trackers(self : Torrent, urls : Array[String]) -> Torrent {
  let tiers = self.trackers.copy()
  let seen : Array[String] = []
  for tier in tiers {
    for url in tier {
      seen.push(url)
    }
  }
  let extra : Array[String] = []
  for url in urls {
    if url.length() > 0 && !seen.contains(url) {
      seen.push(url)
      extra.push(url)
    }
  }
  if extra.length() > 0 {
    tiers.push(extra)
  }
  {
    name: self.name,
    piece_length: self.piece_length,
    raw_info: self.raw_info,
    info_hash_v1: self.info_hash_v1,
    info_hash_v2: self.info_hash_v2,
    meta_version: self.meta_version,
    piece_layer: self.piece_layer,
    trackers: tiers,
    web_seeds: self.web_seeds,
    files: self.files,
    total_length: self.total_length,
    piece_count: self.piece_count,
    piece_hashes_v1: self.piece_hashes_v1,
    piece_layers: self.piece_layers,
    comment: self.comment,
    created_by: self.created_by,
    creation_date: self.creation_date,
  }
}

///|
fn v2_file_piece_count(file : FileEntry, piece_length : Int32) -> Int32 {
  if file.length == 0L {
    0
  } else {
    ((file.length + piece_length.to_int64() - 1L) / piece_length.to_int64()).to_int()
  }
}

///|
/// Number of bytes in a global piece index.
pub fn Torrent::piece_size(self : Torrent, piece_index : Int32) -> Int64 {
  if piece_index < 0 || piece_index >= self.piece_count {
    return 0L
  }
  let pl = self.piece_length.to_int64()
  match self.piece_layer {
    V1 => {
      let start = piece_index.to_int64() * pl
      let remaining = self.total_length - start
      if remaining < pl {
        remaining
      } else {
        pl
      }
    }
    V2 => {
      for file in self.files {
        let count = v2_file_piece_count(file, self.piece_length)
        let end_piece = file.start_piece + count
        if piece_index >= file.start_piece && piece_index < end_piece {
          let local_idx = (piece_index - file.start_piece).to_int64()
          let remaining = file.length - local_idx * pl
          return if remaining < pl { remaining } else { pl }
        }
      }
      0L
    }
  }
}

///|
/// Returns `(file_index, offset_in_file)` for a v2 piece index.
pub fn Torrent::v2_piece_location(
  self : Torrent,
  piece_index : Int32,
) -> (Int32, Int64)? {
  if !(self.piece_layer is V2) {
    return None
  }
  for i in 0..<self.files.length() {
    let file = self.files[i]
    let count = v2_file_piece_count(file, self.piece_length)
    let end_piece = file.start_piece + count
    if piece_index >= file.start_piece && piece_index < end_piece {
      let local_idx = (piece_index - file.start_piece).to_int64()
      return Some((i, local_idx * self.piece_length.to_int64()))
    }
  }
  None
}

///|
/// Expected per-piece hash for v2 torrents when known. For files larger than
/// one piece the hash comes from `piece layers`; for smaller files the pieces
/// root is the piece hash. Returns `None` if no piece layer was available
/// (for example metadata fetched from a magnet link without piece layers).
pub fn Torrent::expected_v2_piece_hash(
  self : Torrent,
  piece_index : Int32,
) -> Bytes? {
  match self.v2_piece_location(piece_index) {
    None => None
    Some((file_index, _offset)) => {
      let file = self.files[file_index]
      let root = match file.pieces_root {
        Some(r) => r
        None => return None
      }
      if file.length <= self.piece_length.to_int64() {
        if piece_index == file.start_piece {
          Some(root)
        } else {
          None
        }
      } else {
        match find_piece_layer(self.piece_layers, root) {
          Some(stored) =>
            match split_piece_layer_hashes(stored) {
              Some(hashes) => {
                let local_idx = piece_index - file.start_piece
                if local_idx >= 0 && local_idx < hashes.length() {
                  Some(hashes[local_idx])
                } else {
                  None
                }
              }
              None => None
            }
          None => None
        }
      }
    }
  }
}

///|
/// Returns the raw stored piece layer for a file's pieces root, if present.
pub fn Torrent::get_piece_layer(self : Torrent, root : Bytes) -> Bytes? {
  find_piece_layer(self.piece_layers, root)
}

///|
/// Inserts or replaces a piece layer entry (used when layers are fetched from
/// peers via BEP 52 hash requests).
pub fn Torrent::set_piece_layer(
  self : Torrent,
  root : Bytes,
  layer : Bytes,
) -> Unit {
  for i in 0..<self.piece_layers.length() {
    if self.piece_layers[i].0.equal(root) {
      self.piece_layers[i] = (root, layer)
      return
    }
  }
  self.piece_layers.push((root, layer))
}

///|
/// Verifies a downloaded piece against the v2 Merkle hashes. Requires the
/// piece layer for files larger than one piece; returns false if unavailable.
pub fn Torrent::verify_v2_piece(
  self : Torrent,
  piece_index : Int32,
  data : Bytes,
) -> Bool {
  match self.v2_piece_location(piece_index) {
    None => false
    Some((file_index, _)) => {
      let file = self.files[file_index]
      let root = match file.pieces_root {
        Some(r) => r
        None => return false
      }
      if file.length <= self.piece_length.to_int64() {
        if piece_index != file.start_piece {
          return false
        }
        match merkle_root_from_data(data) {
          Some(computed) => computed.equal(root)
          None => false
        }
      } else {
        match self.expected_v2_piece_hash(piece_index) {
          Some(expected) =>
            match merkle_piece_hash(data, self.piece_length) {
              Some(computed) => computed.equal(expected)
              None => false
            }
          None => false
        }
      }
    }
  }
}

///|
/// Verifies a piece against the active piece layer (v1 SHA-1 or v2 Merkle).
pub fn Torrent::verify_piece(
  self : Torrent,
  piece_index : Int32,
  data : Bytes,
) -> Bool {
  match self.piece_layer {
    V1 =>
      match self.expected_v1_piece_hash(piece_index) {
        Some(expected) => @sha1.sum(data[:]).equal(expected)
        None => false
      }
    V2 => self.verify_v2_piece(piece_index, data)
  }
}

///|
/// Expected per-piece SHA-1 hash for v1-layer torrents.
pub fn Torrent::expected_v1_piece_hash(
  self : Torrent,
  piece_index : Int32,
) -> Bytes? {
  if piece_index >= 0 && piece_index < self.piece_hashes_v1.length() {
    Some(self.piece_hashes_v1[piece_index])
  } else {
    None
  }
}
