///|
fn map_async_error(what : String, e : Error) -> @common.BtError {
  match e {
    @async.TimeoutError => @common.BtError::Timeout(what)
    _ => @common.BtError::Network(what + ": \{e}")
  }
}

///|
/// Performs an HTTP(S) tracker announce request and parses the response.
pub async fn announce_http(
  url : String,
  req : AnnounceRequest,
  timeout_ms? : Int32,
) -> AnnounceResponse raise @common.BtError {
  let full_url = build_http_announce_url(url, req)
  let limit = match timeout_ms {
    Some(t) => t
    None => 15000
  }
  let result = @async.with_timeout(limit, () => @http.get(full_url[:])) catch {
    e => raise map_async_error("HTTP tracker request failed", e)
  }
  let (header, body) = result
  if header.code != 200 {
    raise @common.BtError::Tracker(
      "HTTP tracker returned status \{header.code}",
    )
  }
  parse_http_response(body.binary())
}

///|
async fn udp_roundtrip(
  client : @socket.UdpClient,
  packet : Bytes,
  timeout_ms : Int32,
  what : String,
) -> Bytes raise @common.BtError {
  @async.with_timeout(timeout_ms, () => {
    client.send(packet[:])
    client.recv()
  }) catch {
    e => raise map_async_error(what, e)
  }
}

///|
/// Performs a BEP 15 UDP tracker announce request.
pub async fn announce_udp(
  url : String,
  req : AnnounceRequest,
  timeout_ms? : Int32,
) -> AnnounceResponse raise @common.BtError {
  validate_request(req)
  let (host, port) = parse_udp_tracker_url(url)
  let limit = match timeout_ms {
    Some(t) => t
    None => 15000
  }
  let addr = @socket.Addr::resolve(host[:], port~) catch {
    e => raise map_async_error("resolve UDP tracker host failed", e)
  }
  let client = @socket.UdpClient(addr) catch {
    e => raise map_async_error("create UDP socket failed", e)
  }
  defer client.close()
  let tx1 = @random.int32()
  let connect_req = build_udp_connect_request(tx1)
  let connect_resp = udp_roundtrip(
    client, connect_req, limit, "UDP connect timed out",
  )
  let connection_id = parse_udp_connect_response(connect_resp, tx1)
  let tx2 = @random.int32()
  let announce_req = build_udp_announce_request(connection_id, req, tx2)
  let announce_resp = udp_roundtrip(
    client, announce_req, limit, "UDP announce timed out",
  )
  parse_udp_announce_response(announce_resp, tx2)
}

///|
/// Dispatches an announce request based on the tracker URL scheme.
pub async fn announce(
  url : String,
  req : AnnounceRequest,
  timeout_ms? : Int32,
) -> AnnounceResponse raise @common.BtError {
  let lower = url.to_lower()
  if lower.has_prefix("http://") || lower.has_prefix("https://") {
    announce_http(url, req, timeout_ms?)
  } else if lower.has_prefix("udp://") {
    announce_udp(url, req, timeout_ms?)
  } else {
    raise @common.BtError::InvalidUri("unsupported tracker scheme: \{url}")
  }
}

///|
/// Announces to several trackers in order, returning the first successful
/// response. Fails with the last error if all trackers fail.
pub async fn announce_all(
  urls : Array[String],
  req : AnnounceRequest,
  timeout_ms? : Int32,
) -> AnnounceResponse raise @common.BtError {
  if urls.length() == 0 {
    raise @common.BtError::Tracker("no trackers available")
  }
  let mut last_error : String = "all trackers failed"
  for url in urls {
    let attempt = Some(announce(url, req, timeout_ms?)) catch {
      @common.BtError::Tracker(m) => {
        last_error = m
        None
      }
      @common.BtError::Network(m) => {
        last_error = m
        None
      }
      @common.BtError::Timeout(m) => {
        last_error = m
        None
      }
      @common.BtError::InvalidUri(m) => {
        last_error = m
        None
      }
      _ => {
        last_error = "tracker announce failed"
        None
      }
    }
    match attempt {
      Some(response) => return response
      None => ()
    }
  }
  raise @common.BtError::Tracker(last_error)
}
