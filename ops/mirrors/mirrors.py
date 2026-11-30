import hashlib
import io
import json
import os
import re
import subprocess
import tarfile
import tempfile
import time
import urllib.request
import zlib
from pathlib import Path

ROOT = Path(os.environ.get("FIORDLAND_ROOT", "/srv/fiordland"))
REPO = ROOT / "repo" / "x86_64"
LASTUPDATE = ROOT / "repo" / "lastupdate"
ISO = ROOT / "iso"
OUT = ROOT / "site" / "mirrors"
STATE = Path(os.environ.get("STATE_DIRECTORY", "/var/lib/fiordland-mirrors")) / "hashes.json"
MAX_LAG = 6 * 3600
KEYRING = Path(__file__).resolve().with_name("fiordland.gpg")
PROBE_BUDGET = 30
NAME = re.compile(r"^[A-Za-z0-9._+@:-]+$")


def write(path, text):
    tmp = path.with_name("." + path.name + ".tmp")
    tmp.write_text(text)
    tmp.chmod(0o644)
    tmp.replace(path)


def digest(path, cache):
    st = path.stat()
    key = f"{path}:{st.st_size}:{st.st_mtime_ns}"
    if key not in cache:
        h = hashlib.sha256()
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(1 << 20), b""):
                h.update(block)
        cache[key] = h.hexdigest()
    return cache[key]


def build_manifest():
    try:
        cache = json.loads(STATE.read_text())
    except (OSError, ValueError):
        cache = {}
    entries = []
    newest = 0
    for path in sorted(REPO.iterdir()):
        if path.is_symlink():
            if path.name not in ("fiordland.db", "fiordland.files", "fiordland.db.sig", "fiordland.files.sig"):
                continue
            if path.resolve().parent != REPO.resolve():
                continue
        if not path.is_file() or not NAME.fullmatch(path.name):
            continue
        newest = max(newest, int(path.stat().st_mtime))
        entries.append(("repo/x86_64/" + path.name, path))
    write(LASTUPDATE, f"{newest}\n")
    entries.append(("repo/lastupdate", LASTUPDATE))
    latest = ISO / "latest.json"
    try:
        current = json.loads(latest.read_text()).get("file", "")
    except (OSError, ValueError, AttributeError):
        current = ""
    image = ISO / current if NAME.fullmatch(current) and current.endswith(".iso") else None
    if image and not image.is_symlink() and image.is_file() and latest.is_file() and not latest.is_symlink():
        entries.append(("iso/" + image.name, image))
        for extra in (".sha256", ".sha256.sig"):
            signed = ISO / (image.name + extra)
            if signed.is_file() and not signed.is_symlink():
                entries.append(("iso/" + signed.name, signed))
        entries.append(("iso/latest.json", latest))
    lines = [f"{digest(p, cache)} {p.stat().st_size} {rel}" for rel, p in entries]
    live = {f"{p}:{p.stat().st_size}:{p.stat().st_mtime_ns}" for _, p in entries}
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps({k: v for k, v in cache.items() if k in live}))
    OUT.mkdir(parents=True, exist_ok=True)
    write(OUT / "manifest.txt", "\n".join(lines) + "\n")
    return newest


def get(url, limit, deadline):
    request = urllib.request.Request(url, headers={"User-Agent": "fiordland-mirror-check"})
    chunks = []
    size = 0
    with urllib.request.urlopen(request, timeout=8) as response:
        while True:
            if time.monotonic() > deadline:
                raise TimeoutError(url)
            block = response.read1(min(65536, limit + 1 - size))
            if not block:
                return b"".join(chunks)
            chunks.append(block)
            size += len(block)
            if size > limit:
                raise ValueError("response too large")


def has_entries(content):
    with tarfile.open(fileobj=io.BytesIO(content), mode="r:gz") as archive:
        return any(member.name.endswith("/desc") for member in archive)


def probe(url):
    started = time.monotonic()
    deadline = started + PROBE_BUDGET
    base = url.rstrip("/")
    try:
        body = get(base + "/repo/lastupdate", 64, deadline).decode().strip()
        content = {}
        for filename, limit in (("fiordland.db", 16 << 20), ("fiordland.db.sig", 64 << 10)):
            content[filename] = get(base + "/repo/x86_64/" + filename, limit, deadline)
            if not content[filename]:
                return {"ok": False, "error": filename + " is empty"}
        with tempfile.TemporaryDirectory() as tmp:
            for filename, data in content.items():
                (Path(tmp) / filename).write_bytes(data)
            verify = subprocess.run(["gpgv", "--keyring", str(KEYRING), "fiordland.db.sig", "fiordland.db"],
                                    cwd=tmp, capture_output=True, timeout=10)
        if verify.returncode:
            return {"ok": False, "error": "fiordland.db signature does not verify"}
        if not has_entries(content["fiordland.db"]):
            return {"ok": False, "error": "fiordland.db has no packages"}
        return {"ok": True, "updated": int(body), "ms": int((time.monotonic() - started) * 1000)}
    except (OSError, ValueError, EOFError, tarfile.TarError, zlib.error, subprocess.TimeoutExpired) as error:
        return {"ok": False, "error": type(error).__name__}


def seen_versions(newest, now):
    path = STATE.with_name("versions.json")
    try:
        seen = {int(k): int(v) for k, v in json.loads(path.read_text()).items()}
    except (OSError, ValueError, AttributeError, TypeError):
        seen = {}
    seen.setdefault(newest, now)
    seen = dict(sorted(seen.items())[-500:])
    path.parent.mkdir(parents=True, exist_ok=True)
    write(path, json.dumps({str(k): v for k, v in seen.items()}))
    return seen


def lag(updated, newest, seen, now):
    if updated >= newest:
        return 0
    behind_since = min((t for v, t in seen.items() if v > updated), default=now)
    return max(0, now - behind_since)


def check(newest):
    mirrors = json.loads((OUT / "mirrors.json").read_text())["mirrors"]
    now = int(time.time())
    seen = seen_versions(newest, now)
    status = {}
    up = []
    for m in mirrors:
        url = m["url"].rstrip("/")
        if not url.startswith("https://") or m.get("disabled"):
            continue
        result = probe(url)
        if result["ok"]:
            result["lag"] = lag(result["updated"], newest, seen, now)
            result["ok"] = result["lag"] <= MAX_LAG
        result["checked"] = now
        status[url] = result
        if result["ok"]:
            up.append((not m.get("primary"), result["ms"], url))
    up.sort()
    write(OUT / "status.json", json.dumps({"updated": now, "mirrors": status}))
    write(OUT / "mirrorlist", "".join(f"Server = {url}/repo/$arch\n" for _, _, url in up))


if __name__ == "__main__":
    check(build_manifest())
