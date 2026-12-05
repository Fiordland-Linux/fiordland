#!/usr/bin/env python3
import hashlib
import hmac
import json
import os
import secrets
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

AGES = ("1", "2", "3", "4")
AGENT = "fiordland-countme/"


def week_of(ts):
    y, w, _ = datetime.fromtimestamp(ts, timezone.utc).isocalendar()
    return f"{y}-W{w:02d}"


class Counter:
    def __init__(self, path, per_address=5, now=time.time, max_addresses=200000):
        self.path = path
        self.per_address = per_address
        self.max_addresses = max_addresses
        self.now = now
        self.lock = threading.Lock()
        self.weeks = self.load()
        self.salt_week = None
        self.salt = b""
        self.seen = {}

    def load(self):
        try:
            with open(self.path) as f:
                data = json.load(f)
        except (OSError, ValueError):
            return {}
        weeks = {}
        for w, counts in (data.get("weeks") or {}).items():
            if isinstance(counts, dict):
                weeks[str(w)] = {a: int(counts.get(a, 0)) for a in AGES}
        return weeks

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"weeks": self.weeks}, f, sort_keys=True)
        os.replace(tmp, self.path)

    def hit(self, age, address):
        if age not in AGES:
            return False
        with self.lock:
            w = week_of(self.now())
            if w != self.salt_week:
                self.salt_week = w
                self.salt = secrets.token_bytes(32)
                self.seen = {}
            key = hmac.new(self.salt, (address or "-").encode(), hashlib.sha256).digest()[:16]
            n = self.seen.get(key, 0)
            if n >= self.per_address or (n == 0 and len(self.seen) >= self.max_addresses):
                return False
            self.seen[key] = n + 1
            counts = self.weeks.setdefault(w, {a: 0 for a in AGES})
            counts[age] += 1
            self.save()
            return True

    def stats(self):
        current = week_of(self.now())
        with self.lock:
            rows = []
            for w in sorted(self.weeks):
                c = self.weeks[w]
                rows.append({
                    "week": w,
                    "complete": w < current,
                    "users": c["2"] + c["3"] + c["4"],
                    "new": c["1"],
                    "ages": dict(c),
                })
        return {"weeks": rows}


def handler_for(counter):
    class Handler(BaseHTTPRequestHandler):
        server_version = "countme"
        sys_version = ""

        def log_message(self, *args):
            pass

        def reply(self, code, body=b"", kind=None, cache="no-store"):
            self.send_response(code)
            self.send_header("Cache-Control", cache)
            if kind:
                self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if body and self.command != "HEAD":
                self.wfile.write(body)

        def do_GET(self):
            url = urlsplit(self.path)
            if url.path == "/countme":
                if self.headers.get("User-Agent", "").startswith(AGENT):
                    age = (parse_qs(url.query).get("age") or [""])[0]
                    counter.hit(age, self.headers.get("CF-Connecting-IP", ""))
                self.reply(204)
            elif url.path == "/stats.json":
                body = json.dumps(counter.stats(), separators=(",", ":")).encode()
                self.reply(200, body, "application/json", "public, max-age=300")
            else:
                self.reply(404)

        do_HEAD = do_GET

    return Handler


def main():
    host, port = os.environ.get("COUNTME_LISTEN", "127.0.0.1:8472").rsplit(":", 1)
    counter = Counter(os.environ.get("STATE_FILE", "/var/lib/fiordland-countme/counts.json"),
                      int(os.environ.get("COUNTME_PER_ADDRESS", "5")))
    ThreadingHTTPServer((host, int(port)), handler_for(counter)).serve_forever()


if __name__ == "__main__":
    main()
