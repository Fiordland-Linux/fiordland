#!/usr/bin/env python3
import argparse
import http.server
import re
import sys
from email.utils import parsedate_to_datetime
from pathlib import Path

ARCHIVE = "https://archive.archlinux.org"
META = re.compile(r"^/stable/(date|manifest\.json)$")
DB = re.compile(r"^/stable/(?:core|extra|multilib)/os/x86_64/((?:core|extra|multilib)\.(?:db|files)(?:\.tar\.gz)?(?:\.sig)?)$")
PKG = re.compile(r"^/stable/(?:core|extra|multilib)/os/x86_64/(([a-z0-9@_+][a-z0-9@._+-]*)-[^-/]+-[^-/]+-[^-/]+\.pkg\.tar\.(?:zst|xz)(?:\.sig)?)$")


def route(path, root):
    m = META.match(path)
    if m:
        return 200, Path(root) / m.group(1)
    m = DB.match(path)
    if m:
        return 200, Path(root) / m.group(1)
    m = PKG.match(path)
    if m:
        name = m.group(2)
        return 302, f"{ARCHIVE}/packages/{name[0]}/{name}/{m.group(1)}"
    return 404, None


class Handler(http.server.BaseHTTPRequestHandler):
    root = "."

    def send(self, head):
        code, target = route(self.path.split("?", 1)[0], self.root)
        if code == 302:
            self.send_response(302)
            self.send_header("Location", target)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if code == 200 and target.is_file():
            data = target.read_bytes()
            stamp = target.stat().st_mtime
            ims = self.headers.get("If-Modified-Since")
            if ims:
                try:
                    if int(stamp) <= parsedate_to_datetime(ims).timestamp():
                        self.send_response(304)
                        self.end_headers()
                        return
                except (TypeError, ValueError):
                    pass
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Last-Modified", self.date_time_string(stamp))
            self.end_headers()
            if not head:
                self.wfile.write(data)
            return
        self.send_response(404)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        self.send(False)

    def do_HEAD(self):
        self.send(True)

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))


def main():
    ap = argparse.ArgumentParser(description="serve a stable release dir the way fiordland-stable.caddy does")
    ap.add_argument("release")
    ap.add_argument("--bind", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8744)
    a = ap.parse_args()
    Handler.root = a.release
    http.server.ThreadingHTTPServer((a.bind, a.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
