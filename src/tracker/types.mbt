///|
pub(all) enum AnnounceEvent {
  Started
  Stopped
  Completed
  None
}

///|
pub fn AnnounceEvent::to_query_value(self : AnnounceEvent) -> String {
  match self {
    Started => "started"
    Stopped => "stopped"
    Completed => "completed"
    None => ""
  }
}

///|
pub(all) struct AnnounceRequest {
  info_hash : Bytes
  peer_id : Bytes
  port : UInt16
  uploaded : Int64
  downloaded : Int64
  left : Int64
  event : AnnounceEvent
  compact : Bool
  num_want : Int32
  key : Int32?
  ip : String?
}

///|
pub fn AnnounceRequest::new(
  info_hash : Bytes,
  peer_id : Bytes,
  port : UInt16,
  left : Int64,
) -> AnnounceRequest {
  {
    info_hash,
    peer_id,
    port,
    uploaded: 0L,
    downloaded: 0L,
    left,
    event: None,
    compact: true,
    num_want: -1,
    key: None,
    ip: None,
  }
}

///|
fn validate_request(req : AnnounceRequest) -> Unit raise @common.BtError {
  if req.info_hash.length() != 20 {
    raise @common.BtError::Tracker("info_hash must be 20 bytes")
  }
  if req.peer_id.length() != 20 {
    raise @common.BtError::Tracker("peer_id must be 20 bytes")
  }
  if req.port == (0).to_uint16() {
    raise @common.BtError::Tracker("port must be non-zero")
  }
  if req.uploaded < 0L || req.downloaded < 0L || req.left < 0L {
    raise @common.BtError::Tracker("transfer counters must be non-negative")
  }
}

///|
#derive(Eq, Debug)
pub(all) struct AnnounceResponse {
  interval : Int32
  min_interval : Int32?
  tracker_id : String?
  complete : Int32
  incomplete : Int32
  peers : Array[@common.PeerAddress]
  warning_message : String?
}
