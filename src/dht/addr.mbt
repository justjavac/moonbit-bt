///|
/// Splits `host:port` or `[v6]:port` into host and port.
/// Splits `host:port` or `[v6]:port` into host and port.
pub fn parse_node_addr(addr : String) -> (String, UInt16) raise @common.BtError {
  let (host, port_text) = if addr.has_prefix("[") {
    match addr.find("]") {
      Some(close) => {
        if close + 1 >= addr.length() || addr[close + 1] != ':' {
          raise @common.BtError::Dht("missing port in node address: \{addr}")
        }
        (addr[1:close].to_owned(), addr[close + 2:addr.length()].to_owned())
      }
      None => raise @common.BtError::Dht("unterminated IPv6 address: \{addr}")
    }
  } else {
    match addr.rev_find(":") {
      Some(colon) =>
        (addr[0:colon].to_owned(), addr[colon + 1:addr.length()].to_owned())
      None =>
        raise @common.BtError::Dht("missing port in node address: \{addr}")
    }
  }
  if host.length() == 0 || port_text.length() == 0 {
    raise @common.BtError::Dht("invalid node address: \{addr}")
  }
  let mut port = 0
  for ch in port_text {
    if ch < '0' || ch > '9' {
      raise @common.BtError::Dht("invalid port in node address: \{addr}")
    }
    port = port * 10 + (ch.to_int() - '0'.to_int())
    if port > 65535 {
      raise @common.BtError::Dht("port out of range in node address: \{addr}")
    }
  }
  if port == 0 {
    raise @common.BtError::Dht("port out of range in node address: \{addr}")
  }
  (host, port.to_uint16())
}

///|
