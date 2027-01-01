///|
/// Resource limits and strictness for bencode decoding.
#derive(Eq, Debug)
pub(all) struct DecodeOptions {
  max_depth : Int32
  max_string_length : Int32
  max_items : Int32
  strict : Bool
}

///|
pub fn DecodeOptions::default() -> DecodeOptions {
  {
    max_depth: 64,
    max_string_length: 256 * 1024 * 1024,
    max_items: 1_000_000,
    strict: false,
  }
}

///|
pub fn DecodeOptions::strict() -> DecodeOptions {
  {
    max_depth: 64,
    max_string_length: 256 * 1024 * 1024,
    max_items: 1_000_000,
    strict: true,
  }
}

///|
priv struct Decoder {
  data : Bytes
  opts : DecodeOptions
  mut pos : Int32
  mut items : Int32
  capture_root : Bool
  root_raw : Array[(Bytes, Bytes)]
}

///|
fn Decoder::peek(self : Decoder) -> Int32? {
  if self.pos < self.data.length() {
    Some(self.data[self.pos].to_int())
  } else {
    None
  }
}

///|
fn Decoder::next(self : Decoder) -> Int32 raise @common.BtError {
  match self.peek() {
    Some(b) => {
      self.pos += 1
      b
    }
    None => raise @common.BtError::Bencode("unexpected end of input")
  }
}

///|
fn Decoder::expect(
  self : Decoder,
  expected : Int32,
) -> Unit raise @common.BtError {
  let b = self.next()
  if b != expected {
    raise @common.BtError::Bencode(
      "expected byte 0x\{expected.to_int()} at offset \{self.pos - 1}",
    )
  }
}

///|
fn Decoder::bump_item(self : Decoder) -> Unit raise @common.BtError {
  self.items += 1
  if self.items > self.opts.max_items {
    raise @common.BtError::Bencode("maximum item count exceeded")
  }
}

///|
fn Decoder::parse_bytes(self : Decoder) -> Bytes raise @common.BtError {
  let start = self.pos
  let mut len = 0L
  let mut digits = 0
  while true {
    match self.peek() {
      Some(b) if b >= 0x30 && b <= 0x39 => {
        if digits == 1 && len == 0L && b != 0x30 {
          // Leading zero before another digit is invalid.
          raise @common.BtError::Bencode(
            "leading zero in byte string length at offset \{start}",
          )
        }
        if digits >= 1 && len == 0L {
          raise @common.BtError::Bencode(
            "leading zero in byte string length at offset \{start}",
          )
        }
        len = len * 10L + (b - 0x30).to_int64()
        if len > self.opts.max_string_length.to_int64() {
          raise @common.BtError::Bencode("byte string exceeds maximum length")
        }
        digits += 1
        self.pos += 1
      }
      Some(0x3A) =>
        if digits == 0 {
          raise @common.BtError::Bencode("missing byte string length")
        } else {
          self.pos += 1
          break
        }
      Some(_) =>
        raise @common.BtError::Bencode(
          "invalid byte string length at offset \{self.pos}",
        )
      None =>
        raise @common.BtError::Bencode(
          "unexpected end of input in byte string length",
        )
    }
  }
  let length = len.to_int()
  if self.pos + length > self.data.length() {
    raise @common.BtError::Bencode("byte string extends past end of input")
  }
  let result = self.data[self.pos:self.pos + length].to_owned()
  self.pos += length
  result
}

///|
fn Decoder::parse_int(self : Decoder) -> Int64 raise @common.BtError {
  self.expect('i'.to_int())
  let negative = if self.peek() == Some('-'.to_int()) {
    self.pos += 1
    true
  } else {
    false
  }
  let start = self.pos
  // Parse the magnitude as UInt64 so that Int64::MIN
  // (-9223372036854775808) is accepted alongside Int64::MAX.
  let max_magnitude : UInt64 = if negative {
    0x8000000000000000UL
  } else {
    0x7FFFFFFFFFFFFFFFUL
  }
  let mut digits = 0
  let mut value = 0UL
  while true {
    match self.peek() {
      Some(b) if b >= 0x30 && b <= 0x39 => {
        let d = (b - 0x30).to_uint64()
        if digits == 0 && d == 0UL {
          self.pos += 1
          if negative || self.peek() != Some(0x65) {
            raise @common.BtError::Bencode(
              "invalid integer with leading zero or -0 at offset \{start}",
            )
          }
          self.pos += 1
          return 0L
        }
        if value > (max_magnitude - d) / 10UL {
          raise @common.BtError::Bencode("integer out of range")
        }
        value = value * 10UL + d
        digits += 1
        self.pos += 1
      }
      Some(0x65) => {
        self.pos += 1
        if digits == 0 {
          raise @common.BtError::Bencode("empty integer")
        }
        return if negative {
          (0UL - value).reinterpret_as_int64()
        } else {
          value.reinterpret_as_int64()
        }
      }
      Some(_) =>
        raise @common.BtError::Bencode(
          "invalid character in integer at offset \{self.pos}",
        )
      None =>
        raise @common.BtError::Bencode("unexpected end of input in integer")
    }
  }
  value.reinterpret_as_int64()
}

///|
fn Decoder::parse_value(
  self : Decoder,
  depth : Int32,
) -> BValue raise @common.BtError {
  if depth > self.opts.max_depth {
    raise @common.BtError::Bencode("maximum nesting depth exceeded")
  }
  self.bump_item()
  match self.peek() {
    None => raise @common.BtError::Bencode("unexpected end of input")
    Some(0x69) => Int(self.parse_int())
    Some(0x6C) => {
      self.pos += 1
      let items : Array[BValue] = []
      while self.peek() != Some(0x65) {
        match self.peek() {
          None => raise @common.BtError::Bencode("unterminated list")
          Some(_) => items.push(self.parse_value(depth + 1))
        }
      }
      self.pos += 1
      List(items)
    }
    Some(0x64) => {
      self.pos += 1
      let entries : Array[(Bytes, BValue)] = []
      let mut last_key : Bytes? = None
      while self.peek() != Some(0x65) {
        match self.peek() {
          None => raise @common.BtError::Bencode("unterminated dictionary")
          Some(b) if b >= 0x30 && b <= 0x39 => ()
          Some(_) =>
            raise @common.BtError::Bencode(
              "dictionary key must be a byte string at offset \{self.pos}",
            )
        }
        let key = self.parse_bytes()
        self.bump_item()
        // Duplicate keys are always rejected; sorted order is enforced only
        // in strict mode so legacy torrents with unsorted dicts still parse.
        match last_key {
          Some(prev) => {
            let cmp = prev.compare(key)
            if cmp == 0 {
              raise @common.BtError::Bencode("duplicate dictionary key")
            }
            if self.opts.strict && cmp > 0 {
              raise @common.BtError::Bencode("dictionary keys are not sorted")
            }
          }
          None => ()
        }
        last_key = Some(key)
        let value_start = self.pos
        let value = self.parse_value(depth + 1)
        if self.capture_root && depth == 0 {
          let raw = self.data[value_start:self.pos].to_owned()
          self.root_raw.push((key, raw))
        }
        entries.push((key, value))
      }
      self.pos += 1
      Dict(entries)
    }
    Some(_) => Bytes(self.parse_bytes())
  }
}

///|
/// Decodes one bencoded value. Trailing bytes are rejected.
pub fn decode(
  data : Bytes,
  options? : DecodeOptions,
) -> BValue raise @common.BtError {
  let opts = match options {
    Some(o) => o
    None => DecodeOptions::default()
  }
  let dec : Decoder = {
    data,
    opts,
    pos: 0,
    items: 0,
    capture_root: false,
    root_raw: [],
  }
  let value = dec.parse_value(0)
  if dec.pos != data.length() {
    raise @common.BtError::Bencode(
      "trailing bytes after bencoded value at offset \{dec.pos}",
    )
  }
  value
}

///|
/// Decodes a bencoded value and also returns the raw byte slices of all
/// top-level dictionary entries. Useful to hash the exact original `info`
/// dictionary bytes without re-encoding.
pub fn decode_with_top_level_raw(
  data : Bytes,
  options? : DecodeOptions,
) -> (BValue, Array[(Bytes, Bytes)]) raise @common.BtError {
  let opts = match options {
    Some(o) => o
    None => DecodeOptions::default()
  }
  let dec : Decoder = {
    data,
    opts,
    pos: 0,
    items: 0,
    capture_root: true,
    root_raw: [],
  }
  let value = dec.parse_value(0)
  if dec.pos != data.length() {
    raise @common.BtError::Bencode(
      "trailing bytes after bencoded value at offset \{dec.pos}",
    )
  }
  (value, dec.root_raw)
}

///|
/// Decodes one bencoded value from the start of `data` and returns the value
/// together with the number of bytes consumed. Trailing bytes are allowed and
/// left to the caller (useful for length-prefixed extension payloads).
pub fn decode_prefix(
  data : Bytes,
  options? : DecodeOptions,
) -> (BValue, Int32) raise @common.BtError {
  let opts = match options {
    Some(o) => o
    None => DecodeOptions::default()
  }
  let dec : Decoder = {
    data,
    opts,
    pos: 0,
    items: 0,
    capture_root: false,
    root_raw: [],
  }
  let value = dec.parse_value(0)
  (value, dec.pos)
}

///|
/// Parses bencode from UTF-8 text (convenience for tests and simple callers).
pub fn decode_string(
  text : String,
  options? : DecodeOptions,
) -> BValue raise @common.BtError {
  decode(@utf8.encode(text[:]), options?)
}
