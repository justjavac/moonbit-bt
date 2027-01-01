///|
/// Lowercase hexadecimal encoding of arbitrary bytes.
pub fn hex_encode(data : Bytes) -> String {
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let out : Array[Char] = []
  for byte in data {
    let value = byte.to_int() & 0xFF
    out.push(digits[(value >> 4) & 0xF])
    out.push(digits[value & 0xF])
  }
  String::from_array(out)
}

///|
fn hex_value(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 'a'.to_int() + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
/// Decodes an even-length hexadecimal string into bytes.
pub fn hex_decode(text : String) -> Bytes raise BtError {
  let chars = text.to_array()
  if chars.length() % 2 != 0 {
    raise BtError::InvalidUri("hex string must have even length")
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < chars.length() {
    let hi = match hex_value(chars[i]) {
      Some(v) => v
      None => raise BtError::InvalidUri("invalid hex character")
    }
    let lo = match hex_value(chars[i + 1]) {
      Some(v) => v
      None => raise BtError::InvalidUri("invalid hex character")
    }
    out.push(((hi << 4) | lo).to_byte())
    i += 2
  }
  Bytes::from_array(out)
}

///|
pub fn bytes_equal(a : BytesView, b : BytesView) -> Bool {
  a.equal(b)
}

///|
pub fn read_u8(data : Bytes, offset : Int32) -> Int32? {
  if offset < 0 || offset >= data.length() {
    None
  } else {
    Some(data[offset].to_int() & 0xFF)
  }
}

///|
pub fn read_u16_be(data : Bytes, offset : Int32) -> Int32? {
  if offset < 0 || offset + 2 > data.length() {
    None
  } else {
    Some(
      ((data[offset].to_int() & 0xFF) << 8) | (data[offset + 1].to_int() & 0xFF),
    )
  }
}

///|
pub fn read_u32_be(data : Bytes, offset : Int32) -> Int64? {
  if offset < 0 || offset + 4 > data.length() {
    None
  } else {
    let v = ((data[offset].to_int() & 0xFF).to_int64() << 24) |
      ((data[offset + 1].to_int() & 0xFF).to_int64() << 16) |
      ((data[offset + 2].to_int() & 0xFF).to_int64() << 8) |
      (data[offset + 3].to_int() & 0xFF).to_int64()
    Some(v)
  }
}

///|
pub fn read_u64_be(data : Bytes, offset : Int32) -> Int64? {
  if offset < 0 || offset + 8 > data.length() {
    None
  } else {
    let mut value = 0L
    for i in 0..<8 {
      value = (value << 8) | (data[offset + i].to_int() & 0xFF).to_int64()
    }
    Some(value)
  }
}
