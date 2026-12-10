#!/bin/sh
# Runs Transmission as either the swarm's seeder or a leecher.
#
#   entrypoint.sh seed   generate test data + .torrent (first run only), then seed it
#   entrypoint.sh leech  download the torrent, verify sha256, exit 0 (pass) / 1 (fail)
#
# Paths and sizes are env-configurable so the same script runs outside Docker.
set -eu

ROLE="${1:-}"
SHARED_DIR="${SHARED_DIR:-/shared}"           # torrent file, checksum, seed data
DATA_DIR="${DATA_DIR:-/data}"                 # where this client downloads to
CONFIG_DIR="${CONFIG_DIR:-/config}"           # transmission state (throwaway)
TRACKER_URL="${TRACKER_URL:-http://tracker:6969/announce}"
FILE_NAME="${FILE_NAME:-bentorrent-e2e.bin}"
SIZE_MB="${SIZE_MB:-64}"
PIECE_KB="${PIECE_KB:-256}"
PEER_PORT="${PEER_PORT:-51413}"
RPC_PORT="${RPC_PORT:-9091}"
LEECH_TIMEOUT="${LEECH_TIMEOUT:-600}"

TORRENT="$SHARED_DIR/$FILE_NAME.torrent"
CHECKSUM="$SHARED_DIR/$FILE_NAME.sha256"
RPC="127.0.0.1:$RPC_PORT"

log() { echo "[$ROLE] $*"; }
tr() { transmission-remote "$RPC" "$@"; }

write_settings() {
  mkdir -p "$CONFIG_DIR" "$DATA_DIR"
  # DHT/PEX/LPD/uTP off so peers are only ever found via our tracker, over TCP.
  # encryption 0 = prefer plaintext (bentorrent doesn't speak MSE).
  cat > "$CONFIG_DIR/settings.json" <<EOF
{
  "download-dir": "$DATA_DIR",
  "incomplete-dir-enabled": false,
  "rename-partial-files": false,
  "dht-enabled": false,
  "pex-enabled": false,
  "lpd-enabled": false,
  "utp-enabled": false,
  "port-forwarding-enabled": false,
  "encryption": 0,
  "peer-port": $PEER_PORT,
  "peer-port-random-on-start": false,
  "rpc-enabled": true,
  "rpc-port": $RPC_PORT,
  "rpc-bind-address": "0.0.0.0",
  "rpc-authentication-required": false,
  "rpc-whitelist-enabled": false,
  "rpc-host-whitelist-enabled": false,
  "ratio-limit-enabled": false,
  "idle-seeding-limit-enabled": false,
  "start-added-torrents": true,
  "message-level": 2
}
EOF
}

start_daemon() {
  write_settings
  transmission-daemon -f -g "$CONFIG_DIR" --logfile "$CONFIG_DIR/transmission.log" &
  DAEMON_PID=$!
  i=0
  until tr -l >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -gt 60 ] && { log "transmission RPC never came up"; cat "$CONFIG_DIR/transmission.log" || true; exit 1; }
    sleep 0.5
  done
  log "transmission-daemon up (pid $DAEMON_PID, peer port $PEER_PORT)"
}

percent_done() {
  # "Percent Done: 42.5%" -> 42.5 ; treats "None"/missing as 0
  tr -t 1 -i | awk -F': ' '/Percent Done/ {gsub("%","",$2); print $2; exit}' | sed 's/^$/0/'
}

case "$ROLE" in
  seed)
    mkdir -p "$SHARED_DIR/seed"
    if [ ! -f "$TORRENT" ]; then
      log "generating ${SIZE_MB}MiB of random data -> $SHARED_DIR/seed/$FILE_NAME"
      dd if=/dev/urandom of="$SHARED_DIR/seed/$FILE_NAME" bs=1M count="$SIZE_MB" 2>/dev/null
      (cd "$SHARED_DIR/seed" && sha256sum "$FILE_NAME") > "$CHECKSUM"
      transmission-create -o "$TORRENT.tmp" -t "$TRACKER_URL" -s "$PIECE_KB" "$SHARED_DIR/seed/$FILE_NAME" >/dev/null
      mv "$TORRENT.tmp" "$TORRENT"   # atomic: others wait for this file to appear
      log "created $TORRENT (piece size ${PIECE_KB}KiB, tracker $TRACKER_URL)"
    else
      log "reusing existing $TORRENT (docker compose down -v to regenerate)"
    fi
    DATA_DIR="$SHARED_DIR/seed"
    start_daemon
    tr -a "$TORRENT" -w "$DATA_DIR" >/dev/null
    tr -t all -v >/dev/null            # hash-check existing data so we come up as a seed
    until [ "$(percent_done)" = "100" ]; do sleep 1; done
    log "seeding $(tr -t 1 -i | awk -F': ' '/Hash:/ {print $2; exit}')"
    while kill -0 "$DAEMON_PID" 2>/dev/null; do
      sleep 15
      log "$(tr -t 1 -i | grep -E 'Uploaded:' | sed 's/^ *//')"
    done
    ;;

  leech)
    log "waiting for $TORRENT"
    until [ -f "$TORRENT" ]; do sleep 1; done
    rm -rf "${DATA_DIR:?}"/* 2>/dev/null || true    # always start from nothing
    start_daemon
    tr -a "$TORRENT" >/dev/null
    start=$(date +%s)
    while :; do
      pct=$(percent_done)
      log "progress ${pct}%"
      tr -t 1 -pi | sed 's/^/    /'
      if [ "$pct" = "100" ]; then
        expected=$(awk '{print $1}' "$CHECKSUM")
        actual=$(sha256sum "$DATA_DIR/$FILE_NAME" | awk '{print $1}')
        if [ "$expected" = "$actual" ]; then
          log "PASS: downloaded $FILE_NAME and sha256 matches ($actual)"
          exit 0
        fi
        log "FAIL: sha256 mismatch expected=$expected actual=$actual"
        exit 1
      fi
      if [ $(( $(date +%s) - start )) -gt "$LEECH_TIMEOUT" ]; then
        log "FAIL: not complete after ${LEECH_TIMEOUT}s"
        tail -n 50 "$CONFIG_DIR/transmission.log" || true
        exit 1
      fi
      sleep 5
    done
    ;;

  *)
    echo "usage: $0 seed|leech" >&2
    exit 2
    ;;
esac
