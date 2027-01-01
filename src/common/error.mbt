///|
/// Unified error type used across the BitTorrent stack.
#derive(Eq, Debug)
pub(all) suberror BtError {
  Bencode(String)
  InvalidTorrent(String)
  InvalidMagnet(String)
  InvalidUri(String)
  Tracker(String)
  Dht(String)
  Peer(String)
  Protocol(String)
  Storage(String)
  Network(String)
  Timeout(String)
  NotFound(String)
  Cancelled(String)
}

///|
/// Human-readable description of any BitTorrent error.
pub fn BtError::message(self : BtError) -> String {
  match self {
    Bencode(m) => "bencode error: \{m}"
    InvalidTorrent(m) => "invalid torrent: \{m}"
    InvalidMagnet(m) => "invalid magnet link: \{m}"
    InvalidUri(m) => "invalid uri: \{m}"
    Tracker(m) => "tracker error: \{m}"
    Dht(m) => "DHT error: \{m}"
    Peer(m) => "peer error: \{m}"
    Protocol(m) => "protocol error: \{m}"
    Storage(m) => "storage error: \{m}"
    Network(m) => "network error: \{m}"
    Timeout(m) => "timeout: \{m}"
    NotFound(m) => "not found: \{m}"
    Cancelled(m) => "cancelled: \{m}"
  }
}

///|
pub fn bt_error(message : String) -> BtError {
  Protocol(message)
}
