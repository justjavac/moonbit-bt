///|
fn print_usage() -> Unit {
  println("moonbit-bt - BitTorrent v1/v2/hybrid client (DHT + magnet + CLI)")
  println("")
  println("Usage:")
  println("  moonbit-bt inspect <torrent-file | magnet-uri>")
  println("  moonbit-bt download <torrent-file | magnet-uri> [options]")
  println("  moonbit-bt dht-serve [--port <port>]")
  println("")
  println("Download options:")
  println("  --out <dir>          Output directory (default: downloads)")
  println("  --port <port>        Local TCP port for announces (default: 6881)")
  println(
    "  --timeout <ms>       Network timeout in milliseconds (default: 8000)",
  )
  println("  --dht                Enable DHT peer discovery")
  println("  --bootstrap <addr>   DHT bootstrap node, repeatable (host:port)")
  println("  --tracker <url>      Override tracker URLs, repeatable")
  println("  --peer <addr>        Add a peer address, repeatable (host:port)")
}

///|
fn parse_uint(text : String, max : Int32) -> Int32? {
  if text.length() == 0 {
    return None
  }
  let mut value = 0
  for ch in text {
    if ch < '0' || ch > '9' {
      return None
    }
    value = value * 10 + (ch.to_int() - '0'.to_int())
    if value > max {
      return None
    }
  }
  Some(value)
}

///|
fn print_torrent_info(torrent : @metainfo.Torrent) -> Unit {
  println("name: \{torrent.name}")
  println("meta version: \{torrent.meta_version}")
  println("piece length: \{torrent.piece_length}")
  println("pieces: \{torrent.piece_count}")
  println("total length: \{torrent.total_length} bytes")
  match torrent.info_hash_v1 {
    Some(h) => println("info hash v1: \{@common.hex_encode(h)}")
    None => ()
  }
  match torrent.info_hash_v2 {
    Some(h) => println("info hash v2: \{@common.hex_encode(h)}")
    None => ()
  }
  println("trackers:")
  for url in torrent.tracker_urls() {
    println("  \{url}")
  }
  println("files:")
  for f in torrent.files {
    println("  \{f.path_string()} (\{f.length} bytes)")
  }
}

///|
async fn inspect_source(source : String) -> Unit {
  if source.to_lower().has_prefix("magnet:") {
    let magnet = @metainfo.Magnet::parse(source) catch {
      e => {
        println("error: \{e.message()}")
        return
      }
    }
    println("magnet link")
    match magnet.display_name {
      Some(name) => println("display name: \{name}")
      None => ()
    }
    match magnet.info_hash_v1 {
      Some(h) => println("info hash v1: \{@common.hex_encode(h)}")
      None => ()
    }
    match magnet.info_hash_v2 {
      Some(h) => println("info hash v2: \{@common.hex_encode(h)}")
      None => ()
    }
    match magnet.exact_length {
      Some(len) => println("exact length: \{len} bytes")
      None => ()
    }
    println("trackers:")
    for url in magnet.trackers {
      println("  \{url}")
    }
    println("peers:")
    for p in magnet.peers {
      println("  \{p}")
    }
  } else {
    let bytes = @fs.read_binary(source[:]) catch {
      _ => {
        println("error: cannot read torrent file: \{source}")
        return
      }
    }
    let torrent = @metainfo.Torrent::parse(bytes) catch {
      e => {
        println("error: \{e.message()}")
        return
      }
    }
    print_torrent_info(torrent)
  }
}

///|
async fn start_download(
  source : String,
  out_dir : String,
  port : Int32,
  timeout_ms : Int32,
  enable_dht : Bool,
  bootstrap : Array[String],
  trackers : Array[String],
  peers : Array[String],
) -> Unit {
  let base = @download.DownloadConfig::new(out_dir)
  let config = {
    ..base,
    port: port.to_uint16(),
    timeout_ms,
    enable_dht,
    bootstrap,
    trackers,
  }
  let result : @download.DownloadStats? = try {
    if source.to_lower().has_prefix("magnet:") {
      Some(@download.download_magnet(source, config))
    } else {
      let bytes_opt : Bytes? = try @fs.read_binary(source[:]) catch {
        _ => None
      } noraise {
        bytes => Some(bytes)
      }
      let bytes = match bytes_opt {
        Some(b) => b
        None =>
          raise @common.BtError::Storage("cannot read torrent file: \{source}")
      }
      let torrent = @metainfo.Torrent::parse(bytes)
      Some(@download.download(torrent, peers, config))
    }
  } catch {
    e => {
      match e {
        @common.BtError::Storage(m) => println("error: \{m}")
        @common.BtError::InvalidTorrent(m) => println("error: \{m}")
        @common.BtError::NotFound(m) => println("error: \{m}")
        @common.BtError::Timeout(m) => println("error: \{m}")
        _ => println("error: download failed")
      }
      None
    }
  } noraise {
    value => value
  }
  match result {
    Some(stats) => {
      println("complete: \{stats.complete}")
      println(
        "pieces: \{stats.pieces_done}/\{stats.pieces_total}, downloaded \{stats.downloaded_bytes} bytes, peers tried: \{stats.peers_used}",
      )
      if stats.complete {
        println("saved to: \{out_dir}")
      }
    }
    None => ()
  }
}

///|
async fn parse_download_args(args : Array[String]) -> Unit noraise {
  if args.length() < 3 {
    print_usage()
    return
  }
  let source = args[2]
  let mut out_dir = "downloads"
  let mut port = 6881
  let mut timeout_ms = 8000
  let mut enable_dht = false
  let bootstrap : Array[String] = []
  let trackers : Array[String] = []
  let peers : Array[String] = []
  let mut i = 3
  let mut valid = true
  while i < args.length() && valid {
    match args[i] {
      "--out" =>
        if i + 1 >= args.length() {
          valid = false
        } else {
          out_dir = args[i + 1]
          i += 2
        }
      "--port" =>
        if i + 1 >= args.length() {
          valid = false
        } else {
          match parse_uint(args[i + 1], 65535) {
            Some(p) if p > 0 => {
              port = p
              i += 2
            }
            _ => valid = false
          }
        }
      "--timeout" =>
        if i + 1 >= args.length() {
          valid = false
        } else {
          match parse_uint(args[i + 1], 600000) {
            Some(t) => {
              timeout_ms = t
              i += 2
            }
            None => valid = false
          }
        }
      "--dht" => {
        enable_dht = true
        i += 1
      }
      "--bootstrap" =>
        if i + 1 >= args.length() {
          valid = false
        } else {
          bootstrap.push(args[i + 1])
          i += 2
        }
      "--tracker" =>
        if i + 1 >= args.length() {
          valid = false
        } else {
          trackers.push(args[i + 1])
          i += 2
        }
      "--peer" =>
        if i + 1 >= args.length() {
          valid = false
        } else {
          peers.push(args[i + 1])
          i += 2
        }
      _ => {
        println("error: unknown option \{args[i]}")
        print_usage()
        valid = false
      }
    }
  }
  if !valid {
    return
  }
  start_download(
    source, out_dir, port, timeout_ms, enable_dht, bootstrap, trackers, peers,
  ) catch {
    _ => ()
  }
}

///|
async fn main {
  let args = @env.args()
  if args.length() < 2 {
    print_usage()
    return
  }
  match args[1] {
    "inspect" =>
      if args.length() < 3 {
        print_usage()
      } else {
        inspect_source(args[2]) catch {
          _ => ()
        }
      }
    "download" => parse_download_args(args)
    "dht-serve" => {
      let mut port = 6881
      if args.length() >= 4 && args[2] == "--port" {
        match parse_uint(args[3], 65535) {
          Some(p) => port = p
          None => {
            println("error: invalid port")
            return
          }
        }
      }
      println("DHT node listening on UDP port \{port}")
      @dht.serve_dht(port.to_uint16()) catch {
        e => println("error: \{e.message()}")
      }
    }
    "--help" | "-h" => print_usage()
    _ => {
      println("error: unknown command \{args[1]}")
      print_usage()
    }
  }
}
