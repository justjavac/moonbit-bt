# `justjavac/bt`

[![coverage](https://img.shields.io/codecov/c/github/justjavac/moonbit-bt/main?label=coverage)](https://codecov.io/gh/justjavac/moonbit-bt)

A pure MoonBit BitTorrent library and CLI: v1/v2/hybrid metainfo and magnet
parsing, HTTP/UDP trackers, BEP 5 DHT, peer wire protocol with BEP 9/10/52
messages, and v1, v2-only and magnet downloads.

## Install

```sh
moon add justjavac/bt
```

## Example

```mbt
///|
async fn example() raise {
  let config = @download.DownloadConfig::new("downloads")
  let stats = @download.download_torrent(torrent_bytes, config)
  println("complete: \{stats.complete}")
}
```

## Packages

- `justjavac/bt/common` — shared errors and peer addresses
- `justjavac/bt/bencode` — bencode types, decoder and canonical encoder
- `justjavac/bt/metainfo` — torrent/magnet parsing, Merkle helpers
- `justjavac/bt/tracker` — HTTP(S) and UDP trackers
- `justjavac/bt/dht` — BEP 5 DHT client, server and packet handler
- `justjavac/bt/peer` — peer wire messages, extended and metadata protocols
- `justjavac/bt/download` — storage, downloader and magnet downloader

See [README.md](README.md) for full documentation, CLI usage and limitations.
