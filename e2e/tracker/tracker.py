#!/usr/bin/env python3
"""
Minimal HTTP BitTorrent tracker for local end-to-end testing.

Why not opentracker? bentorrent does not send `compact=1` and only parses the
dictionary peer list ({ip, port, peer id}). Most off-the-shelf trackers only
return the compact form, so this one honours `compact` and defaults to the
dictionary model.

Endpoints:
  GET /announce   BEP 3 announce
  GET /stats      JSON dump of every swarm (handy for debugging)
  GET /health     200 once some swarm has >= MIN_PEERS peers, else 503.
                  docker-compose uses this to hold bentorrent back until the
                  seeder and leecher have announced, because bentorrent only
                  announces once at startup.
"""

import json
import os
import socket
import struct
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT = int(os.environ.get("TRACKER_PORT", "6969"))
INTERVAL = int(os.environ.get("ANNOUNCE_INTERVAL", "30"))
MIN_PEERS = int(os.environ.get("MIN_PEERS", "2"))
PEER_TTL = INTERVAL * 3

# info_hash(bytes) -> peer_id(bytes) -> dict
swarms: dict[bytes, dict[bytes, dict]] = {}
lock = threading.Lock()


def bencode(value) -> bytes:
    if isinstance(value, int):
        return b"i%de" % value
    if isinstance(value, str):
        value = value.encode()
    if isinstance(value, bytes):
        return b"%d:%s" % (len(value), value)
    if isinstance(value, list):
        return b"l" + b"".join(bencode(v) for v in value) + b"e"
    if isinstance(value, dict):
        items = sorted((k.encode() if isinstance(k, str) else k, v) for k, v in value.items())
        return b"d" + b"".join(bencode(k) + bencode(v) for k, v in items) + b"e"
    raise TypeError(f"cannot bencode {type(value)}")


def expire_locked(now: float) -> None:
    for info_hash in list(swarms):
        peers = swarms[info_hash]
        for pid in [p for p, v in peers.items() if now - v["seen"] > PEER_TTL]:
            del peers[pid]
        if not peers:
            del swarms[info_hash]


class Handler(BaseHTTPRequestHandler):
    def _send(self, code: int, body: bytes, ctype: str = "text/plain") -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):  # quieter default logging
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/announce":
            return self.announce(url.query)
        if url.path == "/stats":
            return self.stats()
        if url.path == "/health":
            with lock:
                expire_locked(time.time())
                biggest = max((len(p) for p in swarms.values()), default=0)
            ok = biggest >= MIN_PEERS
            return self._send(200 if ok else 503, f"peers={biggest} need={MIN_PEERS}\n".encode())
        self._send(404, b"not found\n")

    def announce(self, query: str):
        # latin-1 keeps the percent-decoded binary info_hash/peer_id byte-exact
        q = parse_qs(query, encoding="latin-1", keep_blank_values=True)

        def get(name, default=None):
            v = q.get(name)
            return v[0] if v else default

        try:
            info_hash = get("info_hash").encode("latin-1")
            peer_id = get("peer_id").encode("latin-1")
            port = int(get("port"))
        except (AttributeError, TypeError, ValueError):
            return self._send(200, bencode({"failure reason": "missing info_hash, peer_id or port"}))
        if len(info_hash) != 20:
            return self._send(200, bencode({"failure reason": "info_hash must be 20 bytes"}))

        left = int(get("left", "0") or 0)
        event = get("event", "")
        compact = get("compact", "0") == "1"
        numwant = int(get("numwant", "50") or 50)
        ip = self.client_address[0]
        now = time.time()

        with lock:
            expire_locked(now)
            swarm = swarms.setdefault(info_hash, {})
            if event == "stopped":
                swarm.pop(peer_id, None)
            else:
                swarm[peer_id] = {"ip": ip, "port": port, "left": left, "seen": now}
            others = [(pid, p) for pid, p in swarm.items() if pid != peer_id][:numwant]
            complete = sum(1 for p in swarm.values() if p["left"] == 0)
            incomplete = len(swarm) - complete

        print(
            f"announce ih={info_hash.hex()[:12]} peer={peer_id[:8]!r} ip={ip}:{port} "
            f"left={left} event={event or '-'} compact={int(compact)} -> {len(others)} peers",
            flush=True,
        )

        if compact:
            peers = b"".join(socket.inet_aton(p["ip"]) + struct.pack(">H", p["port"]) for _, p in others)
        else:
            peers = [{"peer id": pid, "ip": p["ip"], "port": p["port"]} for pid, p in others]

        self._send(
            200,
            bencode(
                {
                    "interval": INTERVAL,
                    "min interval": max(5, INTERVAL // 3),
                    "complete": complete,
                    "incomplete": incomplete,
                    "peers": peers,
                }
            ),
        )

    def stats(self):
        with lock:
            expire_locked(time.time())
            out = {
                ih.hex(): [
                    {"peer_id": pid.decode("latin-1"), "ip": p["ip"], "port": p["port"], "left": p["left"]}
                    for pid, p in peers.items()
                ]
                for ih, peers in swarms.items()
            }
        self._send(200, json.dumps(out, indent=2).encode() + b"\n", "application/json")


if __name__ == "__main__":
    print(f"tracker listening on :{PORT} (interval={INTERVAL}s, healthy at {MIN_PEERS} peers)", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
