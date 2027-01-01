# moonbit-bt

[![coverage](https://img.shields.io/codecov/c/github/justjavac/moonbit-bt/main?label=coverage)](https://codecov.io/gh/justjavac/moonbit-bt)

A pure MoonBit BitTorrent client library and CLI. It parses `.torrent` files and
magnet links, talks to HTTP(S) and UDP trackers, runs a BEP 5 DHT node, speaks
the BitTorrent peer wire protocol with BEP 9 metadata exchange and BEP 10
extensions, and downloads v1, v2 and hybrid torrents — including **v2-only**
torrents and **v2-only magnet links** with BEP 52 hash requests.

Only `moonbitlang/core` is required; there are no third-party dependencies.

## Features

- **Bencode** — decoder with resource limits and raw top-level byte slices for
  exact info-hash computation, canonical sorted encoder, strict mode, and
  prefix decoding for length-prefixed extension payloads.
- **Metainfo** — v1, v2 (BEP 52) and hybrid `.torrent` parsing with path
  traversal protection, piece-layer validation, SHA-1 / SHA-256 info hashes,
  Merkle tree helpers, and magnet link parsing/serialization (BEP 9 style
  `xt=urn:btih` hex/base32 and `xt=urn:btmh:1220...`, `dn`, `tr`, `ws`, `xl`,
  `x.pe`, unknown parameters preserved).
- **Trackers** — BEP 3 HTTP(S) announce, BEP 15 UDP announce, compact IPv4/IPv6
  and dictionary peer lists, and multi-tracker fallback (`announce_all`).
- **DHT (BEP 5)** — 160-bit node IDs, k-bucket routing table, KRPC queries and
  responses (`ping`, `find_node`, `get_peers`, `announce_peer`), compact node
  info, bound announce tokens, an in-memory `DhtState` packet handler, an async
  `DhtClient` with iterative `get_peers` lookup, and an async `DhtServer`.
- **Peer protocol** — BEP 3 handshake and all core messages, BEP 6/52 reject,
  BEP 10 extended handshake, BEP 9 `ut_metadata` metadata download, and BEP 52
  `hash request` / `hashes` / `hash reject` messages.
- **Download** — file-backed piece storage with safe paths, v1 piece mapping
  across files, v2 file-aligned piece mapping, per-piece verification, peer
  discovery via trackers and/or DHT, sequential peer downloads, and magnet
  downloads that fetch metadata and missing v2 piece layers from peers.
- **CLI** — bundled example with `inspect`, `download` and `dht-serve`.

## Packages

| Package | Import | Key APIs |
| --- | --- | --- |
| `justjavac/bt/common` | `@common` | `BtError`, `PeerAddress`, hex/byte helpers |
| `justjavac/bt/bencode` | `@bencode` | `BValue`, `decode`, `decode_prefix`, `encode`, `decode_with_top_level_raw` |
| `justjavac/bt/metainfo` | `@metainfo` | `Torrent::parse`, `from_info_bytes`, `Magnet::parse`, Merkle helpers |
| `justjavac/bt/tracker` | `@tracker` | `announce`, `announce_http`, `announce_udp`, `build_http_announce_url`, packet helpers |
| `justjavac/bt/dht` | `@dht` | `DhtClient`, `DhtServer`, `DhtState`, `RoutingTable`, KRPC builders/parsers |
| `justjavac/bt/peer` | `@peer` | `PeerSession`, `Handshake`, `PeerMessage`, `Bitfield`, BEP 9/10 helpers |
| `justjavac/bt/download` | `@download` | `DownloadConfig`, `download`, `download_torrent`, `download_magnet`, `DownloadStats` |

## Install

```sh
moon add justjavac/bt
```

## Target Support

The protocol, parser and storage code builds on all four backends (`native`,
`wasm`, `wasm-gc`, `js`). Running sockets, HTTP trackers, the DHT client/server,
peer sessions and downloads requires `native` or `wasm`, because those targets
provide `moonbitlang/core/async/socket`, `async/http` and `async/fs`.

## Quick Start: Inspect

```moonbit
///|
fn main {
  let bytes = @fs.read_binary("debian.torrent")
  let torrent = @metainfo.Torrent::parse(bytes)
  println("name = \{torrent.name}")
  println("pieces = \{torrent.piece_count}, length = \{torrent.total_length}")
  match torrent.info_hash_v1 {
    Some(h) => println("v1 info hash = \{@common.hex_encode(h)}")
    None => ()
  }
  match torrent.info_hash_v2 {
    Some(h) => println("v2 info hash = \{@common.hex_encode(h)}")
    None => ()
  }
}
```

## Quick Start: Download a Torrent

```moonbit
///|
async fn main {
  let config = {
    ..@download.DownloadConfig::new("downloads"),
    timeout_ms: 10000,
    enable_dht: true,
    bootstrap: ["router.bittorrent.com:6881", "dht.transmissionbt.com:6881"],
  }
  let stats = @download.download_torrent(torrent_bytes, config)
  println("complete = \{stats.complete} (\{stats.pieces_done}/\{stats.pieces_total})")
}
```

### Download a Magnet Link

```moonbit
///|
let stats = @download.download_magnet(
  "magnet:?xt=urn:btmh:1220<64-hex-v2-hash>&tr=udp://tracker.example:6969/announce",
  @download.DownloadConfig::new("downloads"),
)
```

For a v2-only magnet the client:

1. discovers peers from `x.pe`, trackers and (when enabled) the DHT using the
   truncated 20-byte v2 info hash;
2. connects to a peer and downloads the info dictionary with BEP 9
   `ut_metadata`, verifying it against the magnet SHA-256 hash;
3. fetches missing piece layers for files larger than one piece using BEP 52
   `hash request` messages, verifying each response against `pieces root` via
   the Merkle proof hashes;
4. downloads every piece in the v2 piece address space and verifies each piece
   with `Torrent::verify_piece` before writing it to disk.

## Piece Layering and Verification

- v1 and hybrid torrents use the SHA-1 piece layer (`piece_layer = V1`).
- v2-only torrents use the BEP 52 piece layer (`piece_layer = V2`): files are
  aligned to piece boundaries with possible alignment gaps, and each piece is
  verified by the Merkle tree. Files at most one piece long verify the Merkle
  root of the downloaded data against `pieces root`; larger files verify the
  piece-layer hash against `piece layers` entries.

## DHT

```moonbit
///|
let cfg = @dht.DhtConfig::new(["router.bittorrent.com:6881"], 6881)
let client = @dht.DhtClient::new(cfg)
let result = client.get_peers(info_hash_20)
for peer in result.peers {
  println(peer.to_string())
}
```

`DhtServer::bind(port)` creates a UDP node that answers `ping`, `find_node`,
`get_peers` and `announce_peer`; `DhtServer::run()` processes packets forever.
`DhtState` is a pure packet handler (routing table, token validation, in-memory
peer store) and can be used without sockets in tests or custom transports.

## CLI

The CLI lives in `examples/cli`:

```sh
cd examples
moon run cli -- --help
moon run cli -- inspect magnet:?xt=urn:btih:<40-hex>
moon run cli -- inspect path/to/file.torrent
moon run cli -- download file.torrent --out downloads
moon run cli -- download "magnet:?xt=urn:btmh:1220<64-hex>" --out downloads --dht \
  --bootstrap router.bittorrent.com:6881
moon run cli -- dht-serve --port 6881
```

Download options: `--out`, `--port`, `--timeout`, `--dht`, `--bootstrap`,
`--tracker`, `--peer`.

## Testing

```sh
moon fmt --check
moon check --target all --deny-warn
moon test --target all
```

Tests include pure protocol round-trips (bencode, metainfo, magnet, tracker
packets, KRPC, bitfield, peer messages, ut_metadata) and local end-to-end
network tests on `native`: DHT server/client query cycle, BEP 9 metadata fetch
over TCP, v1 download, v2-only download, and v2-only magnet download including
piece-layer retrieval.

## Limitations

- No seeding/upload serving, PEX (BEP 11), web seeds, uTP, or selective file
  ranges yet; the downloader connects to peers sequentially.
- Trackers and DHT are implemented, but the local peer port is not a listening
  peer server; incoming peer connections are not accepted.
- `wasm` sockets/fs are compiled but end-to-end networking is tested on
  `native`.

## License

MIT
