import functools
import importlib.util
import io
import json
import os
import subprocess
import tarfile
import threading
import time
import zlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest

SOURCE = Path(__file__).with_name("mirrors.py")


def load(name="mirrors_under_test"):
    spec = importlib.util.spec_from_file_location(name, SOURCE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.fixture(scope="module")
def signer(tmp_path_factory):
    home = tmp_path_factory.mktemp("gnupg")
    home.chmod(0o700)
    env = {**os.environ, "GNUPGHOME": str(home)}
    subprocess.run(["gpg", "--batch", "--passphrase", "", "--quick-gen-key", "mirror@test", "ed25519", "sign", "never"],
                   env=env, check=True, capture_output=True)
    exported = subprocess.run(["gpg", "--batch", "--export", "mirror@test"], env=env, check=True, capture_output=True).stdout
    keyring = home / "keyring.gpg"
    keyring.write_bytes(exported)

    def sign(path):
        subprocess.run(["gpg", "--batch", "--yes", "--detach-sign", "-o", str(path) + ".sig", str(path)],
                       env=env, check=True, capture_output=True)

    return keyring, sign


def database(entries=("pkg-1.0-1/desc",)):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
        for name in entries:
            data = b"%NAME%\npkg\n"
            info = tarfile.TarInfo(name)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


class Handler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path.endswith("/slow"):
            self.send_response(200)
            self.send_header("Content-Length", "100")
            self.end_headers()
            for _ in range(100):
                self.wfile.write(b"1")
                self.wfile.flush()
                time.sleep(0.05)
            return
        super().do_GET()


def serve(root):
    server = ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(root)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_port}"


def mirror(root, signer, db=None, aliases=True, sign_db=True):
    keyring, sign = signer
    repo = root / "repo" / "x86_64"
    repo.mkdir(parents=True)
    (root / "repo" / "lastupdate").write_text(f"{int(time.time())}\n")
    tarball = repo / "fiordland.db.tar.gz"
    tarball.write_bytes(db if db is not None else database())
    if sign_db:
        sign(tarball)
    if aliases:
        (repo / "fiordland.db").symlink_to("fiordland.db.tar.gz")
        if sign_db:
            (repo / "fiordland.db.sig").symlink_to("fiordland.db.tar.gz.sig")


@pytest.fixture
def probe(signer):
    module = load()
    module.KEYRING = signer[0]
    return module.probe, module


def run(root, fn):
    server, url = serve(root)
    try:
        return fn(url)
    finally:
        server.shutdown()


def test_complete_mirror_is_healthy(tmp_path, signer, probe):
    mirror(tmp_path, signer)
    result = run(tmp_path, probe[0])
    assert result["ok"] is True
    assert result["updated"] > 0


def test_missing_short_database_alias_is_not_healthy(tmp_path, signer, probe):
    mirror(tmp_path, signer, aliases=False)
    assert run(tmp_path, probe[0])["ok"] is False


def test_missing_signature_alias_is_not_healthy(tmp_path, signer, probe):
    mirror(tmp_path, signer)
    (tmp_path / "repo/x86_64/fiordland.db.sig").unlink()
    assert run(tmp_path, probe[0])["ok"] is False


def test_database_not_matching_signature_is_not_healthy(tmp_path, signer, probe):
    mirror(tmp_path, signer)
    (tmp_path / "repo/x86_64/fiordland.db.tar.gz").write_bytes(database(("other-2.0-1/desc",)))
    assert run(tmp_path, probe[0])["ok"] is False


def test_database_without_packages_or_not_an_archive_is_not_healthy(tmp_path, signer, probe):
    mirror(tmp_path, signer, db=database(()))
    assert run(tmp_path, probe[0])["ok"] is False
    other = tmp_path / "second"
    other.mkdir()
    mirror(other, signer, db=b"not a tarball")
    assert run(other, probe[0])["ok"] is False


def corrupt_database():
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, format=tarfile.GNU_FORMAT, mode="w") as archive:
        for i in range(2):
            data = b"%FILES%\n" * 32768
            info = tarfile.TarInfo(f"pkg{i}-1.0-1/files")
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
    deflate = zlib.compressobj(9, zlib.DEFLATED, -15)
    body = deflate.compress(buffer.getvalue()[:512 + (8 << 15)]) + deflate.flush(zlib.Z_SYNC_FLUSH)
    return b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff" + body + b"\xff\xff\xff\xff"


def test_unsigned_corrupt_database_is_rejected_without_parsing(tmp_path, signer, probe):
    mirror(tmp_path, signer)
    (tmp_path / "repo/x86_64/fiordland.db.tar.gz").write_bytes(corrupt_database())
    module = probe[1]
    parsed = []
    original = module.has_entries
    module.has_entries = lambda content: parsed.append(1) or original(content)
    result = run(tmp_path, probe[0])
    assert result == {"ok": False, "error": "fiordland.db signature does not verify"}
    assert parsed == []


def test_signed_corrupt_database_is_not_healthy(tmp_path, signer, probe):
    mirror(tmp_path, signer, db=corrupt_database())
    assert run(tmp_path, probe[0])["ok"] is False


def test_stalled_response_hits_the_deadline(tmp_path, signer, probe):
    module = probe[1]
    server, url = serve(tmp_path)
    try:
        started = time.monotonic()
        with pytest.raises(TimeoutError):
            module.get(url + "/slow", 1000, started + 0.3)
        assert time.monotonic() - started < 3
    finally:
        server.shutdown()


def test_oversize_response_is_rejected(tmp_path, signer, probe):
    mirror(tmp_path, signer, db=database() + b"\0" * (70 << 10))
    module = probe[1]
    server, url = serve(tmp_path)
    try:
        with pytest.raises(ValueError):
            module.get(url + "/repo/x86_64/fiordland.db", 1024, time.monotonic() + 5)
    finally:
        server.shutdown()


def test_publisher_lists_aliases_and_signatures(tmp_path):
    root = tmp_path / "root"
    repo = root / "repo" / "x86_64"
    repo.mkdir(parents=True)
    (root / "iso").mkdir()
    for name in ("fiordland.db.tar.gz", "fiordland.db.tar.gz.sig"):
        (repo / name).write_bytes(b"x" + name.encode())
    (repo / "fiordland.db").symlink_to("fiordland.db.tar.gz")
    (repo / "fiordland.db.sig").symlink_to("fiordland.db.tar.gz.sig")
    (repo / "escape.db").symlink_to("/etc/hostname")
    iso = root / "iso"
    (iso / "f.iso").write_bytes(b"iso")
    (iso / "latest.json").write_text('{"file": "f.iso"}')
    (iso / "f.iso.sha256").write_text("sum")
    (iso / "f.iso.sha256.sig").symlink_to("/etc/hostname")
    (iso / "g.iso.sha256").write_text("old")
    old = dict(os.environ)
    os.environ.update(FIORDLAND_ROOT=str(root), STATE_DIRECTORY=str(tmp_path / "state"))
    try:
        load("mirrors_publisher").build_manifest()
    finally:
        os.environ.clear()
        os.environ.update(old)
    manifest = (root / "site" / "mirrors" / "manifest.txt").read_text().splitlines()
    listed = {line.split()[2] for line in manifest}
    assert {"repo/x86_64/fiordland.db", "repo/x86_64/fiordland.db.sig", "repo/x86_64/fiordland.db.tar.gz",
            "repo/x86_64/fiordland.db.tar.gz.sig"} <= listed
    assert "repo/x86_64/escape.db" not in listed
    assert {"iso/f.iso", "iso/latest.json", "iso/f.iso.sha256"} <= listed
    assert "iso/f.iso.sha256.sig" not in listed and "iso/g.iso.sha256" not in listed


def test_check_leaves_unhealthy_mirror_out_of_the_mirrorlist(tmp_path, signer):
    module = load()
    module.OUT = tmp_path
    module.STATE = tmp_path / "state" / "hashes.json"
    (tmp_path / "mirrors.json").write_text(json.dumps({"mirrors": [
        {"url": "https://good.example", "primary": True}, {"url": "https://bad.example"}]}))
    now = int(time.time())
    module.probe = lambda url: {"ok": True, "updated": now, "ms": 5} if "good" in url else {"ok": False, "error": "x"}
    module.check(now)
    assert (tmp_path / "mirrorlist").read_text() == "Server = https://good.example/repo/$arch\n"
    assert json.loads((tmp_path / "status.json").read_text())["mirrors"]["https://bad.example"]["ok"] is False


def run_check(module, tmp_path, newest, now, updated, monkeypatch):
    module.OUT = tmp_path
    module.STATE = tmp_path / "state" / "hashes.json"
    (tmp_path / "mirrors.json").write_text(json.dumps({"mirrors": [{"url": "https://m.example"}]}))
    module.probe = lambda url: {"ok": True, "updated": updated, "ms": 5}
    monkeypatch.setattr(module.time, "time", lambda: now)
    module.check(newest)
    return json.loads((tmp_path / "status.json").read_text())["mirrors"]["https://m.example"]


def test_mirror_behind_a_fresh_update_stays_healthy(tmp_path, monkeypatch):
    module = load()
    old, new, now = 1_000_000, 1_900_000, 2_000_000
    status = run_check(module, tmp_path, new, now, old, monkeypatch)
    assert status["ok"] is True and status["lag"] == 0
    status = run_check(module, tmp_path, new, now + 3600, old, monkeypatch)
    assert status["ok"] is True and status["lag"] == 3600


def test_mirror_behind_for_longer_than_max_lag_is_down(tmp_path, monkeypatch):
    module = load()
    old, new, now = 1_000_000, 1_900_000, 2_000_000
    run_check(module, tmp_path, new, now, old, monkeypatch)
    status = run_check(module, tmp_path, new, now + module.MAX_LAG + 1, old, monkeypatch)
    assert status["ok"] is False and status["lag"] == module.MAX_LAG + 1
    assert (tmp_path / "mirrorlist").read_text() == ""


def test_lag_counts_from_the_first_version_the_mirror_missed(tmp_path, monkeypatch):
    module = load()
    old, mid, new, now = 1_000_000, 1_500_000, 1_900_000, 2_000_000
    run_check(module, tmp_path, mid, now, old, monkeypatch)
    status = run_check(module, tmp_path, new, now + module.MAX_LAG + 1, old, monkeypatch)
    assert status["ok"] is False
    status = run_check(module, tmp_path, new, now + module.MAX_LAG + 2, mid, monkeypatch)
    assert status["ok"] is True and status["lag"] == 1


def test_synced_mirror_has_no_lag_and_bad_state_is_ignored(tmp_path, monkeypatch):
    module = load()
    (tmp_path / "state").mkdir()
    (tmp_path / "state" / "versions.json").write_text("not json")
    status = run_check(module, tmp_path, 1_900_000, 2_000_000, 1_900_000, monkeypatch)
    assert status["ok"] is True and status["lag"] == 0
