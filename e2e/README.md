# End-to-end swarm test

Runs bentorrent in a private swarm with real [Transmission](https://transmissionbt.com/) clients and a local tracker, and checks it can both **download** from and **upload** to a real peer.

```
                seed_net                         leech_net
  ┌──────────────────────────────┐   ┌──────────────────────────────┐
  │  seeder (Transmission, 100%) │   │ leecher (Transmission, 0%)   │
  │              ▲               │   │              ▲               │
  │              │  download     │   │   upload     │               │
  │              └──── bentorrent ───────────────────┘               │
  │                     tracker (on both networks)                   │
  └──────────────────────────────┘   └──────────────────────────────┘
```

The seeder and leecher share no network. The only way the leecher can finish is if bentorrent pulls every piece from the seeder **and** serves them to the leecher. The leecher checks the sha256 of what it got and its exit code becomes the test result.

## Run

From the repo root:

```sh
docker compose -f e2e/docker-compose.yml up --build --exit-code-from leecher
echo $?   # 0 = PASS
```

Look for `[leech] PASS: ... sha256 matches` in the output.

Clean up (also throws away the generated test file, so the next run makes a new one):

```sh
docker compose -f e2e/docker-compose.yml down -v
```

### Knobs

Set these as environment variables when you run `docker compose`:

| Variable        | Default | Meaning                                        |
|-----------------|---------|------------------------------------------------|
| `SIZE_MB`       | 64      | size of the random test file (first run only)  |
| `PIECE_KB`      | 256     | torrent piece size (first run only)            |
| `LEECH_TIMEOUT` | 600     | seconds before the leecher declares FAIL       |
| `RUST_LOG`      | info    | bentorrent log level                           |

`SIZE_MB` and `PIECE_KB` only apply when the test file is generated. Run `down -v` after changing them.

## Poking at it while it runs

- Tracker state: `curl localhost:6969/stats`
- Seeder web UI: http://localhost:9091 · Leecher web UI: http://localhost:9092
- Peer table: `docker compose -f e2e/docker-compose.yml exec leecher transmission-remote -t 1 -pi`. Flag `D` = downloading from that peer, `d` = wants to but is choked.
- bentorrent logs only: `docker compose -f e2e/docker-compose.yml logs -f bentorrent`

## How it fits together

- **tracker/**: a ~150-line Python HTTP tracker. It's custom because bentorrent doesn't send `compact=1` and only parses the dictionary peer list, which most trackers no longer return. `/health` turns healthy once the seeder and leecher have announced.
- **bentorrent waits for that health check**, because it announces only once at startup and needs both Transmission peers to already be in the swarm.
- **transmission/entrypoint.sh**: on first run, `seed` generates the random file, its sha256 and the `.torrent`, then seeds it. `leech` downloads into an empty dir, verifies the hash, and exits 0 or 1. DHT, PEX, LPD, uTP and encryption are off, so the tracker is the only way peers find each other, over plain TCP.
- bentorrent writes its download to the `bentorrent_data` volume (via `TMPDIR`).

## Known limits (bentorrent, not the harness)

- bentorrent doesn't listen for incoming connections, so it only talks to peers that were in its single tracker response.
- It doesn't re-announce, so restart the `bentorrent` service if it starts before the other peers.
