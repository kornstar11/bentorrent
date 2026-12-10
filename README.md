# Bentorrent
This is a project to attempt to understand and develop a Bittorrent peer, it is not meant to be a real fully featured peer.
## Sources:
* https://wiki.theory.org/BitTorrentSpecification#Tracker_HTTP.2FHTTPS_Protocol
* https://www.bittorrent.org/beps/bep_0003.html

## Running

```
$ RUST_LOG=info cargo run -- -f ./test_data/debian-13.2.0-amd64-netinst.iso.torrent
```

## End-to-end test against real clients

`docker compose -f e2e/docker-compose.yml up --build --exit-code-from leecher` runs bentorrent between a Transmission seeder and a Transmission leecher on separate networks, so it must both download and upload. See [e2e/README.md](e2e/README.md).

## Profiling
Done with [Samply](https://github.com/mstange/samply) 

`$ cargo build --profile profiling && RUST_LOG=info samply record ./target/profiling/bentorrent`
