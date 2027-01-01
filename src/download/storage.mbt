///|
/// File-backed piece storage mapped through the torrent's piece address space.
pub(all) struct Storage {
  output_dir : String
  torrent : @metainfo.Torrent
  files : Array[@fs.File?]
}

///|
fn dirname_of(path : String) -> String {
  match path.rev_find("/") {
    Some(i) => path[0:i].to_owned()
    None => ""
  }
}

///|
fn storage_path(self : Storage, file_index : Int32) -> String {
  let rel = self.torrent.files[file_index].path_string()
  if self.output_dir.length() == 0 {
    rel
  } else if self.output_dir.has_suffix("/") {
    self.output_dir + rel
  } else {
    self.output_dir + "/" + rel
  }
}

///|
/// Opens (creating directories as needed) piece storage for a torrent.
pub async fn Storage::open(
  output_dir : String,
  torrent : @metainfo.Torrent,
) -> Storage raise @common.BtError {
  @fs.mkdir(output_dir[:], recursive=true, allow_existing=true) catch {
    _ =>
      raise @common.BtError::Storage(
        "failed to create output directory: \{output_dir}",
      )
  }
  let files : Array[@fs.File?] = []
  for _ in 0..<torrent.files.length() {
    files.push(None)
  }
  { output_dir, torrent, files, }
}

///|
async fn Storage::open_file_for(
  self : Storage,
  file_index : Int32,
) -> @fs.File raise @common.BtError {
  match self.files[file_index] {
    Some(f) => f
    None => {
      let path = storage_path(self, file_index)
      let parent = dirname_of(path)
      if parent.length() > 0 {
        @fs.mkdir(parent[:], recursive=true, allow_existing=true) catch {
          _ =>
            raise @common.BtError::Storage(
              "failed to create directory for \{path}",
            )
        }
      }
      let file = @fs.open(
        path[:],
        mode=@fs.Mode::ReadWrite,
        create_mode=@fs.CreateMode::OpenOrCreate,
      ) catch {
        _ => raise @common.BtError::Storage("failed to open file: \{path}")
      }
      self.files[file_index] = Some(file)
      file
    }
  }
}

///|
async fn Storage::write_at(
  self : Storage,
  file_index : Int32,
  offset : Int64,
  data : Bytes,
) -> Unit raise @common.BtError {
  if data.length() == 0 {
    return
  }
  let file = self.open_file_for(file_index)
  file.at(offset).write(data[:]) catch {
    _ => raise @common.BtError::Storage("failed to write file data")
  }
}

///|
async fn Storage::read_at(
  self : Storage,
  file_index : Int32,
  offset : Int64,
  length : Int32,
) -> Bytes raise @common.BtError {
  if length == 0 {
    return b""
  }
  let file = self.open_file_for(file_index)
  let view = file.at(offset)
  let data = view.read_exactly(length) catch {
    _ => raise @common.BtError::Storage("failed to read file data")
  }
  data
}

///|
async fn Storage::write_piece_v1(
  self : Storage,
  piece_index : Int32,
  data : Bytes,
) -> Unit raise @common.BtError {
  let piece_start = piece_index.to_int64() *
    self.torrent.piece_length.to_int64()
  let piece_end = piece_start + data.length().to_int64()
  for i in 0..<self.torrent.files.length() {
    let file = self.torrent.files[i]
    let file_start = file.offset_v1
    let file_end = file_start + file.length
    let overlap_start = if piece_start > file_start {
      piece_start
    } else {
      file_start
    }
    let overlap_end = if piece_end < file_end { piece_end } else { file_end }
    if overlap_start < overlap_end {
      let data_offset = (overlap_start - piece_start).to_int()
      let length = (overlap_end - overlap_start).to_int()
      let slice = data[data_offset:data_offset + length].to_owned()
      self.write_at(i, overlap_start - file_start, slice)
    }
  }
}

///|
async fn Storage::read_piece_v1(
  self : Storage,
  piece_index : Int32,
) -> Bytes raise @common.BtError {
  let piece_start = piece_index.to_int64() *
    self.torrent.piece_length.to_int64()
  let size = self.torrent.piece_size(piece_index).to_int()
  let buffer = FixedArray::make(size, b"\x00"[0])
  for i in 0..<self.torrent.files.length() {
    let file = self.torrent.files[i]
    if file.length == 0L {
      continue
    }
    let file_start = file.offset_v1
    let file_end = file_start + file.length
    let piece_end = piece_start + size.to_int64()
    let overlap_start = if piece_start > file_start {
      piece_start
    } else {
      file_start
    }
    let overlap_end = if piece_end < file_end { piece_end } else { file_end }
    if overlap_start < overlap_end {
      let data_offset = (overlap_start - piece_start).to_int()
      let length = (overlap_end - overlap_start).to_int()
      let chunk = self.read_at(i, overlap_start - file_start, length)
      for j in 0..<length {
        buffer[data_offset + j] = chunk[j]
      }
    }
  }
  Bytes::from_array(buffer[:])
}

///|
/// Writes one verified piece using the active piece layer (v1 or v2).
pub async fn Storage::write_piece(
  self : Storage,
  piece_index : Int32,
  data : Bytes,
) -> Unit raise @common.BtError {
  match self.torrent.piece_layer {
    @metainfo.V1 => self.write_piece_v1(piece_index, data)
    @metainfo.V2 =>
      match self.torrent.v2_piece_location(piece_index) {
        Some((file_index, offset)) => self.write_at(file_index, offset, data)
        None =>
          raise @common.BtError::Storage(
            "invalid v2 piece index \{piece_index}",
          )
      }
  }
}

///|
/// Reads one piece from disk using the active piece layer.
pub async fn Storage::read_piece(
  self : Storage,
  piece_index : Int32,
) -> Bytes raise @common.BtError {
  match self.torrent.piece_layer {
    @metainfo.V1 => self.read_piece_v1(piece_index)
    @metainfo.V2 => {
      let size = self.torrent.piece_size(piece_index).to_int()
      match self.torrent.v2_piece_location(piece_index) {
        Some((file_index, offset)) => self.read_at(file_index, offset, size)
        None =>
          raise @common.BtError::Storage(
            "invalid v2 piece index \{piece_index}",
          )
      }
    }
  }
}

///|
/// Flushes and closes all opened file handles.
pub async fn Storage::close(self : Storage) -> Unit noraise {
  for i in 0..<self.files.length() {
    match self.files[i] {
      Some(file) => {
        file.sync(only_data=true) catch {
          _ => ()
        }
        file.close()
        self.files[i] = None
      }
      None => ()
    }
  }
}
