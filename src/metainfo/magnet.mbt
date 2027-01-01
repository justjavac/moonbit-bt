///|
/// Parsed `magnet:` link.
#derive(Eq, Debug)
pub(all) struct Magnet {
  info_hash_v1 : Bytes?
  info_hash_v2 : Bytes?
  display_name : String?
  trackers : Array[String]
  web_seeds : Array[String]
  exact_length : Int64?
  peers : Array[String]
  extra : Array[(String, String)]
}

///|
fn parse_btih(text : String) -> Bytes raise @common.BtError {
  if text.length() == 40 {
    let bytes = @common.hex_decode(text) catch {
      _ => raise @common.BtError::InvalidMagnet("invalid hex btih")
    }
    if bytes.length() != 20 {
      raise @common.BtError::InvalidMagnet("btih must be 20 bytes")
    }
    return bytes
  }
  if text.length() == 32 {
    let bytes = @base32.decode(text[:]) catch {
      _ => raise @common.BtError::InvalidMagnet("invalid base32 btih")
    }
    if bytes.length() != 20 {
      raise @common.BtError::InvalidMagnet("btih must be 20 bytes")
    }
    return bytes
  }
  raise @common.BtError::InvalidMagnet(
    "btih must be 40 hex or 32 base32 characters",
  )
}

///|
fn parse_btmh(text : String) -> Bytes raise @common.BtError {
  if !text.has_prefix("1220") {
    raise @common.BtError::InvalidMagnet(
      "btmh multicodec must be sha2-256 (1220)",
    )
  }
  if text.length() != 4 + 64 {
    raise @common.BtError::InvalidMagnet(
      "btmh must be 1220 + 64 hex characters",
    )
  }
  let bytes = @common.hex_decode(text) catch {
    _ => raise @common.BtError::InvalidMagnet("invalid hex btmh")
  }
  if bytes.length() != 34 ||
    bytes[0].to_int() != 0x12 ||
    bytes[1].to_int() != 0x20 {
    raise @common.BtError::InvalidMagnet("invalid btmh multihash")
  }
  bytes[2:34].to_owned()
}

///|
fn magnet_decode_text(
  bytes : Bytes,
  what : String,
) -> String raise @common.BtError {
  @utf8.decode(bytes[:]) catch {
    _ => raise @common.BtError::InvalidMagnet("\{what} is not valid UTF-8")
  }
}

///|
fn magnet_decode_percent(
  text : String,
  what : String,
) -> Bytes raise @common.BtError {
  @percent.decode_to_bytes(text[:]) catch {
    _ =>
      raise @common.BtError::InvalidMagnet(
        "invalid percent encoding in \{what}",
      )
  }
}

///|
fn parse_xt(value : Bytes) -> (Bytes?, Bytes?) raise @common.BtError {
  let text = magnet_decode_text(value, "xt")
  let lower = text.to_lower()
  if lower.has_prefix("urn:btih:") {
    let hash = parse_btih(text[9:text.length()].to_owned())
    (Some(hash), None)
  } else if lower.has_prefix("urn:btmh:") {
    let hash = parse_btmh(text[9:text.length()].to_owned())
    (None, Some(hash))
  } else {
    (None, None)
  }
}

///|
/// Parses a magnet URI. At least one `xt=urn:btih:` or `xt=urn:btmh:` hash is
/// required.
pub fn Magnet::parse(uri : String) -> Magnet raise @common.BtError {
  let colon = match uri.find(":") {
    Some(i) => i
    None => raise @common.BtError::InvalidMagnet("missing magnet scheme")
  }
  if uri[0:colon].to_owned().to_lower() != "magnet" {
    raise @common.BtError::InvalidMagnet("scheme must be magnet")
  }
  let question = match uri.find("?") {
    Some(i) => i
    None => raise @common.BtError::InvalidMagnet("magnet link has no query")
  }
  let query = uri[question + 1:uri.length()].to_owned()
  let mut info_hash_v1 : Bytes? = None
  let mut info_hash_v2 : Bytes? = None
  let mut display_name : String? = None
  let trackers : Array[String] = []
  let web_seeds : Array[String] = []
  let mut exact_length : Int64? = None
  let peers : Array[String] = []
  let extra : Array[(String, String)] = []
  for raw_part in query.split("&") {
    let part = raw_part.to_owned()
    if part.length() == 0 {
      continue
    }
    let eq = match part.find("=") {
      Some(i) => i
      None =>
        raise @common.BtError::InvalidMagnet("parameter missing '=': \{part}")
    }
    let key = part[0:eq].to_owned()
    let raw_value = part[eq + 1:part.length()].to_owned()
    match key {
      "xt" => {
        let value = magnet_decode_percent(raw_value, "xt")
        let (v1, v2) = parse_xt(value)
        match v1 {
          Some(hash) =>
            match info_hash_v1 {
              Some(existing) =>
                if !existing.equal(hash) {
                  raise @common.BtError::InvalidMagnet(
                    "conflicting btih values",
                  )
                }
              None => info_hash_v1 = Some(hash)
            }
          None => ()
        }
        match v2 {
          Some(hash) =>
            match info_hash_v2 {
              Some(existing) =>
                if !existing.equal(hash) {
                  raise @common.BtError::InvalidMagnet(
                    "conflicting btmh values",
                  )
                }
              None => info_hash_v2 = Some(hash)
            }
          None => ()
        }
      }
      "dn" => {
        let value = magnet_decode_percent(raw_value, "dn")
        display_name = Some(magnet_decode_text(value, "dn"))
      }
      "tr" => {
        let value = magnet_decode_percent(raw_value, "tr")
        let url = magnet_decode_text(value, "tr")
        if url.length() > 0 && !trackers.contains(url) {
          trackers.push(url)
        }
      }
      "ws" => {
        let value = magnet_decode_percent(raw_value, "ws")
        let url = magnet_decode_text(value, "ws")
        if url.length() > 0 && !web_seeds.contains(url) {
          web_seeds.push(url)
        }
      }
      "xl" => {
        let value = magnet_decode_percent(raw_value, "xl")
        let text = magnet_decode_text(value, "xl")
        let parsed = parse_decimal_int64(text)
        if parsed < 0L {
          raise @common.BtError::InvalidMagnet("xl must be non-negative")
        }
        exact_length = Some(parsed)
      }
      "x.pe" => {
        let value = magnet_decode_percent(raw_value, "x.pe")
        let peer = magnet_decode_text(value, "x.pe")
        if peer.length() > 0 && !peers.contains(peer) {
          peers.push(peer)
        }
      }
      _ => {
        let value = magnet_decode_percent(raw_value, key)
        let text = @utf8.decode_lossy(value[:])
        extra.push((key, text))
      }
    }
  }
  if info_hash_v1 is None && info_hash_v2 is None {
    raise @common.BtError::InvalidMagnet(
      "magnet link must include xt=urn:btih or xt=urn:btmh",
    )
  }
  {
    info_hash_v1,
    info_hash_v2,
    display_name,
    trackers,
    web_seeds,
    exact_length,
    peers,
    extra,
  }
}

///|
fn parse_decimal_int64(text : String) -> Int64 raise @common.BtError {
  if text.length() == 0 {
    raise @common.BtError::InvalidMagnet("empty integer value")
  }
  let mut value = 0L
  for ch in text {
    if ch < '0' || ch > '9' {
      raise @common.BtError::InvalidMagnet("invalid integer value: \{text}")
    }
    let d = (ch.to_int() - '0'.to_int()).to_int64()
    if value > (9223372036854775807L - d) / 10L {
      raise @common.BtError::InvalidMagnet("integer value out of range")
    }
    value = value * 10L + d
  }
  value
}

///|
fn magnet_enc(text : String) -> String {
  @percent.encode_bytes(@utf8.encode(text[:]))
}

///|
/// Serializes the magnet link back to its canonical URI form.
pub fn Magnet::to_uri(self : Magnet) -> String {
  let parts : Array[String] = []
  match self.info_hash_v1 {
    Some(hash) => parts.push("xt=urn:btih:" + @common.hex_encode(hash))
    None => ()
  }
  match self.info_hash_v2 {
    Some(hash) => parts.push("xt=urn:btmh:1220" + @common.hex_encode(hash))
    None => ()
  }
  match self.display_name {
    Some(name) => parts.push("dn=" + magnet_enc(name))
    None => ()
  }
  for url in self.trackers {
    parts.push("tr=" + magnet_enc(url))
  }
  for url in self.web_seeds {
    parts.push("ws=" + magnet_enc(url))
  }
  match self.exact_length {
    Some(len) => parts.push("xl=" + len.to_string())
    None => ()
  }
  for peer in self.peers {
    parts.push("x.pe=" + magnet_enc(peer))
  }
  for pair in self.extra {
    parts.push(magnet_enc(pair.0) + "=" + magnet_enc(pair.1))
  }
  "magnet:?" + parts.join("&")
}

///|
/// The primary info hash, preferring v1 when both are present.
pub fn Magnet::info_hash(self : Magnet) -> Bytes? {
  match self.info_hash_v1 {
    Some(v) => Some(v)
    None => self.info_hash_v2
  }
}

///|
/// Builds a magnet link from a parsed torrent.
pub fn Magnet::from_torrent(torrent : Torrent) -> Magnet {
  let trackers : Array[String] = []
  for url in torrent.tracker_urls() {
    trackers.push(url)
  }
  {
    info_hash_v1: torrent.info_hash_v1,
    info_hash_v2: torrent.info_hash_v2,
    display_name: Some(torrent.name),
    trackers,
    web_seeds: torrent.web_seeds.copy(),
    exact_length: if torrent.total_length > 0L {
      Some(torrent.total_length)
    } else {
      None
    },
    peers: [],
    extra: [],
  }
}
