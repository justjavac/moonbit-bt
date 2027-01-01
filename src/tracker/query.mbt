///|
fn hex_digit(v : Int32) -> Char {
  if v < 10 {
    ('0'.to_int() + v).unsafe_to_char()
  } else {
    ('A'.to_int() + v - 10).unsafe_to_char()
  }
}

///|
/// Percent-encodes arbitrary bytes, leaving RFC 3986 unreserved characters.
pub fn percent_encode_bytes(data : Bytes) -> String {
  let out = StringBuilder()
  for b in data {
    let v = b.to_int()
    let unreserved = (v >= 'A'.to_int() && v <= 'Z'.to_int()) ||
      (v >= 'a'.to_int() && v <= 'z'.to_int()) ||
      (v >= '0'.to_int() && v <= '9'.to_int()) ||
      v == '-'.to_int() ||
      v == '_'.to_int() ||
      v == '.'.to_int() ||
      v == '~'.to_int()
    if unreserved {
      out.write_char(v.unsafe_to_char())
    } else {
      out.write_char('%')
      out.write_char(hex_digit(v / 16))
      out.write_char(hex_digit(v % 16))
    }
  }
  out.to_string()
}

///|
/// Builds a tracker announce URL by appending BitTorrent query parameters.
pub fn build_http_announce_url(
  base : String,
  req : AnnounceRequest,
) -> String raise @common.BtError {
  validate_request(req)
  let sep = if base.contains("?") { "&" } else { "?" }
  let parts : Array[String] = [
    "info_hash=" + percent_encode_bytes(req.info_hash),
    "peer_id=" + percent_encode_bytes(req.peer_id),
    "port=" + req.port.to_int().to_string(),
    "uploaded=" + req.uploaded.to_string(),
    "downloaded=" + req.downloaded.to_string(),
    "left=" + req.left.to_string(),
    "compact=" + (if req.compact { "1" } else { "0" }),
  ]
  if req.event.to_query_value().length() > 0 {
    parts.push("event=" + req.event.to_query_value())
  }
  if req.num_want >= 0 {
    parts.push("numwant=" + req.num_want.to_string())
  }
  match req.key {
    Some(k) => parts.push("key=" + k.to_int64().to_string())
    None => ()
  }
  match req.ip {
    Some(ip) => parts.push("ip=" + percent_encode_bytes(@utf8.encode(ip[:])))
    None => ()
  }
  base + sep + parts.join("&")
}
