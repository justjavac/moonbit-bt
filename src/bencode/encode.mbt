///|
fn write_bytes(out : @buffer.Buffer, data : Bytes) -> Unit {
  out.write_string_utf8(data.length().to_string()[:])
  out.write_byte(':'.to_int().to_byte())
  out.write_bytesview(data[:])
}

///|
fn write_value(out : @buffer.Buffer, value : BValue) -> Unit {
  match value {
    Int(v) => {
      out.write_byte('i'.to_int().to_byte())
      out.write_string_utf8(v.to_string()[:])
      out.write_byte('e'.to_int().to_byte())
    }
    Bytes(v) => write_bytes(out, v)
    List(items) => {
      out.write_byte('l'.to_int().to_byte())
      for item in items {
        write_value(out, item)
      }
      out.write_byte('e'.to_int().to_byte())
    }
    Dict(entries) => {
      out.write_byte('d'.to_int().to_byte())
      let sorted = entries.copy()
      // Canonical bencode sorts dictionary keys by raw byte value. Use a
      // simple insertion sort; torrent dictionaries are small.
      for i in 1..<sorted.length() {
        let current = sorted[i]
        let mut j = i - 1
        while j >= 0 && sorted[j].0.compare(current.0) > 0 {
          sorted[j + 1] = sorted[j]
          j -= 1
        }
        sorted[j + 1] = current
      }
      for i in 0..<sorted.length() {
        if i > 0 && sorted[i - 1].0.compare(sorted[i].0) == 0 {
          // Still encode deterministically; callers should avoid duplicates.
        }
        write_bytes(out, sorted[i].0)
        write_value(out, sorted[i].1)
      }
      out.write_byte('e'.to_int().to_byte())
    }
  }
}

///|
/// Encodes a value into canonical bencode (dictionary keys sorted by raw
/// bytes).
pub fn encode(value : BValue) -> Bytes {
  let out = @buffer.Buffer::Buffer()
  write_value(out, value)
  out.to_bytes()
}

///|
/// Convenience helper for building dictionary entries.
pub fn entry(key : String, value : BValue) -> (Bytes, BValue) {
  (@utf8.encode(key[:]), value)
}
