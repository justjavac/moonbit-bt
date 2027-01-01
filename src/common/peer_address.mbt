///|
/// A parsed tracker/DHT peer endpoint. IP bytes are stored in network order
/// (4 bytes for IPv4, 16 bytes for IPv6) so this type works on every target.
#derive(Eq, Debug)
pub(all) enum PeerAddress {
  V4(Bytes, UInt16)
  V6(Bytes, UInt16)
}

///|
pub fn PeerAddress::port(self : PeerAddress) -> UInt16 {
  match self {
    V4(_, port) | V6(_, port) => port
  }
}

///|
pub fn PeerAddress::ip_bytes(self : PeerAddress) -> Bytes {
  match self {
    V4(bytes, _) | V6(bytes, _) => bytes
  }
}

///|
pub fn PeerAddress::is_ipv6(self : PeerAddress) -> Bool {
  match self {
    V4(_, _) => false
    V6(_, _) => true
  }
}

///|
fn format_ipv4(bytes : Bytes) -> String {
  "\{bytes[0].to_int()}.\{bytes[1].to_int()}.\{bytes[2].to_int()}.\{bytes[3].to_int()}"
}

///|
fn format_ipv6(bytes : Bytes) -> String {
  let groups : Array[String] = []
  for i in 0..<8 {
    let hi = bytes[i * 2].to_int() & 0xFF
    let lo = bytes[i * 2 + 1].to_int() & 0xFF
    let value = (hi << 8) | lo
    let digits : Array[Char] = [
      '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e',
      'f',
    ]
    let chars : Array[Char] = []
    chars.push(digits[(value >> 12) & 0xF])
    chars.push(digits[(value >> 8) & 0xF])
    chars.push(digits[(value >> 4) & 0xF])
    chars.push(digits[value & 0xF])
    groups.push(String::from_array(chars))
  }
  groups.join(":")
}

///|
/// Formats the address as an unbracketed IPv4 or IPv6 literal.
pub fn PeerAddress::ip_string(self : PeerAddress) -> String {
  match self {
    V4(bytes, _) => format_ipv4(bytes)
    V6(bytes, _) => format_ipv6(bytes)
  }
}

///|
/// Formats the address with a port (IPv6 uses `[addr]:port`).
pub fn PeerAddress::to_string(self : PeerAddress) -> String {
  match self {
    V4(bytes, port) => "\{format_ipv4(bytes)}:\{port}"
    V6(bytes, port) => "[\{format_ipv6(bytes)}]:\{port}"
  }
}

///|
/// Parses a textual IPv4 address into 4 bytes.
pub fn parse_ipv4(text : String) -> Bytes? {
  let parts = text.split(".").to_array()
  if parts.length() != 4 {
    return None
  }
  let out : Array[Byte] = []
  for part in parts {
    let s = part.to_owned()
    if s.length() == 0 || s.length() > 3 {
      return None
    }
    let mut value = 0
    for ch in s {
      if ch < '0' || ch > '9' {
        return None
      }
      value = value * 10 + (ch.to_int() - '0'.to_int())
    }
    if value > 255 {
      return None
    }
    out.push(value.to_byte())
  }
  Some(Bytes::from_array(out))
}

///|
/// Parses tracker compact peer list entries (6 bytes IPv4+port each).
pub fn parse_compact_peers_v4(data : Bytes) -> Array[PeerAddress] {
  let out : Array[PeerAddress] = []
  let count = data.length() / 6
  for i in 0..<count {
    let start = i * 6
    let ip = data[start:start + 4].to_owned()
    let port = ((data[start + 4].to_int() & 0xFF) << 8) |
      (data[start + 5].to_int() & 0xFF)
    out.push(V4(ip, port.to_uint16()))
  }
  out
}

///|
/// Parses `peers6` compact entries (18 bytes IPv6+port each).
pub fn parse_compact_peers_v6(data : Bytes) -> Array[PeerAddress] {
  let out : Array[PeerAddress] = []
  let count = data.length() / 18
  for i in 0..<count {
    let start = i * 18
    let ip = data[start:start + 16].to_owned()
    let port = ((data[start + 16].to_int() & 0xFF) << 8) |
      (data[start + 17].to_int() & 0xFF)
    out.push(V6(ip, port.to_uint16()))
  }
  out
}

///|
/// Encodes an IPv4 peer as the 6-byte compact tracker format.
pub fn PeerAddress::to_compact_v4(self : PeerAddress) -> Bytes? {
  match self {
    V4(ip, port) =>
      if ip.length() != 4 {
        None
      } else {
        let out : Array[Byte] = [ip[0], ip[1], ip[2], ip[3]]
        out.push(((port.to_int() >> 8) & 0xFF).to_byte())
        out.push((port.to_int() & 0xFF).to_byte())
        Some(Bytes::from_array(out))
      }
    V6(_, _) => None
  }
}
