import base64
import gzip
import io
import json
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import serve
import stablectl as sc


def desc(name, version, base=None, repo_arch="x86_64", **lists):
    out = {"FILENAME": [f"{name}-{version}-{repo_arch}.pkg.tar.zst"], "NAME": [name], "BASE": [base or name], "VERSION": [version], "ARCH": [repo_arch], "PGPSIG": ["iQ=="]}
    for k, v in lists.items():
        out[k.upper()] = v
    return "".join(f"%{k}%\n" + "".join(x + "\n" for x in v) + "\n" for k, v in out.items()).encode()


def pkg(name, version, base=None, files=(), **lists):
    return {"name": name, "version": version, "desc": desc(name, version, base, **lists), "files": list(files)}


def write_snapshot(root, repos):
    root = Path(root)
    root.mkdir(parents=True, exist_ok=True)
    for repo in sc.REPOS:
        pkgs = repos.get(repo, [])
        for ext in ("db", "files"):
            buf = io.BytesIO()
            with tarfile.open(fileobj=buf, mode="w:gz") as t:
                for p in pkgs:
                    entry = f"{p['name']}-{p['version']}"
                    parts = [("desc", p["desc"])]
                    if ext == "files":
                        parts.append(("files", ("%FILES%\n" + "".join(f + "\n" for f in p["files"])).encode()))
                    for leaf, data in parts:
                        ti = tarfile.TarInfo(f"{entry}/{leaf}")
                        ti.size = len(data)
                        t.addfile(ti, io.BytesIO(data))
            (root / f"{repo}.{ext}").write_bytes(buf.getvalue())
    return root


def snaps(tmp_path, base, source):
    return sc.Snapshot(write_snapshot(tmp_path / "base", base)), sc.Snapshot(write_snapshot(tmp_path / "source", source))


@pytest.mark.parametrize("a,b,want", [
    ("1.0", "1.0", 0), ("1.0", "1.1", -1), ("1.10", "1.9", 1), ("1.0a", "1.0", -1), ("1.0", "1.0.1", -1),
    ("1:1.0-1", "2.0-1", 1), ("1.0-2", "1.0-10", -1), ("1.0rc1", "1.0", -1), ("1.0.a", "1.0.1", -1),
    ("7.3.6.arch1-1", "7.3.4.arch1-2", 1), ("2:5.2.0-1", "1:9.0-1", 1), ("161.0-1", "160.0.2-1", 1),
    ("1.0-1", "1.0", 0), ("a", "1", -1),
])
def test_vercmp(a, b, want):
    assert sc.vercmp(a, b) == want
    assert sc.vercmp(b, a) == -want


@pytest.mark.skipif(not shutil.which("vercmp"), reason="no vercmp binary")
def test_vercmp_matches_pacman():
    vs = ["1.0", "1.0.1", "1.0a", "1.0rc1", "1:0.1", "1.0-2", "1.0-10", "1.0.a", "1.0+1", "1.0_1", "2.0", "20251116", "1.0~b", "0.13.0-1", "0.12.1-3"]
    for a in vs:
        for b in vs:
            got = int(subprocess.run(["vercmp", a, b], capture_output=True, text=True, check=True).stdout)
            assert sc.vercmp(a, b) == max(-1, min(1, got)), (a, b)


def test_parse_dep_and_provides():
    assert sc.parse_dep("glibc>=2.40") == ("glibc", ">=", "2.40")
    assert sc.parse_dep("libfoo.so=1-64") == ("libfoo.so", "=", "1-64")
    assert sc.parse_dep("sh") == ("sh", None, None)
    p = sc.Pkg(desc("bash", "5.3-1", provides=["sh", "libreadline.so=8-64"]), "core")
    assert p.provides_dep("sh", None, None)
    assert p.provides_dep("libreadline.so", "=", "8-64")
    assert not p.provides_dep("libreadline.so", ">=", "9")
    assert p.provides_dep("bash", ">=", "5")


def test_split_package_and_dropped_subpackage(tmp_path):
    base = {"extra": [pkg("ff", "1-1", depends=["nss"]), pkg("ff-i18n", "1-1", "ff"), pkg("ff-old", "1-1", "ff"), pkg("nss", "1-1")]}
    source = {"extra": [pkg("ff", "2-1", depends=["nss"]), pkg("ff-i18n", "2-1", "ff"), pkg("nss", "1-1")]}
    s, t = snaps(tmp_path, base, source)
    chosen, m = sc.resolve(s, t, ["ff"])
    assert chosen == {"ff": "requested"}
    assert m["ff"].version == "2-1" and m["ff-i18n"].version == "2-1"
    assert "ff-old" not in m
    assert m["nss"].origin == "base"


def test_not_newer_is_skipped(tmp_path):
    s, t = snaps(tmp_path, {"core": [pkg("a", "2-1")]}, {"core": [pkg("a", "2-1")]})
    log = []
    chosen, _ = sc.resolve(s, t, ["a"], log=log)
    assert chosen == {} and "not newer" in log[0]


def test_unsatisfied_dep_pulls_provider(tmp_path):
    base = {"core": [pkg("a", "1-1")]}
    source = {"core": [pkg("a", "2-1", depends=["libnew"]), pkg("newlib", "1-1", provides=["libnew"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, m = sc.resolve(s, t, ["a"])
    assert set(chosen) == {"a", "newlib"}
    assert m["newlib"].origin == "source"


def test_versioned_dep_pulls_newer(tmp_path):
    base = {"core": [pkg("a", "1-1", depends=["b>=1"]), pkg("b", "1-1")]}
    source = {"core": [pkg("a", "2-1", depends=["b>=2"]), pkg("b", "2-1")]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["a"])
    assert set(chosen) == {"a", "b"}


def test_exact_dep_from_other_base_is_pulled(tmp_path):
    base = {"extra": [pkg("nvidia-utils", "1-1"), pkg("lib32-nvidia-utils", "1-1", depends=["nvidia-utils=1"])]}
    source = {"extra": [pkg("nvidia-utils", "2-1"), pkg("lib32-nvidia-utils", "2-1", depends=["nvidia-utils=2"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["nvidia-utils"])
    assert set(chosen) == {"nvidia-utils", "lib32-nvidia-utils"}
    assert "overlay changed" in chosen["lib32-nvidia-utils"]


def test_kernel_module_dir(tmp_path):
    base = {"core": [pkg("linux", "7.3.4.arch1-2", files=["usr/lib/modules/", "usr/lib/modules/7.3.4-arch1-2/", "usr/lib/modules/7.3.4-arch1-2/kernel/"]),
                     pkg("vhba", "1-5", files=["usr/lib/modules/", "usr/lib/modules/7.3.4-arch1-2/", "usr/lib/modules/7.3.4-arch1-2/extramodules/"])]}
    source = {"core": [pkg("linux", "7.3.6.arch1-1", files=["usr/lib/modules/", "usr/lib/modules/7.3.6-arch1-1/"]),
                       pkg("vhba", "1-6", files=["usr/lib/modules/", "usr/lib/modules/7.3.6-arch1-1/"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["linux"])
    assert set(chosen) == {"linux", "vhba"}
    assert "usr/lib/modules/7.3.4-arch1-2/" in chosen["vhba"]


def test_soname_bump_pulls_rebuilds(tmp_path):
    base = {"extra": [pkg("libjxl", "0.12-1", files=["usr/lib/libjxl.so.0.12", "usr/lib/libjxl.so.0.12.1"], provides=["libjxl.so=0.12-64"]),
                      pkg("viewer", "1-1", depends=["libjxl"]),
                      pkg("newstyle", "1-1", depends=["libjxl.so=0.12-64"]),
                      pkg("ffmpeg", "1-1", depends=["libjxl"])]}
    source = {"extra": [pkg("libjxl", "0.13-1", files=["usr/lib/libjxl.so.0.13", "usr/lib/libjxl.so.0.13.0"], provides=["libjxl.so=0.13-64"]),
                        pkg("viewer", "1-2", depends=["libjxl"]),
                        pkg("newstyle", "1-2", depends=["libjxl.so=0.13-64"]),
                        pkg("ffmpeg", "2-1", depends=["libjxl"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, m = sc.resolve(s, t, ["ffmpeg"])
    assert set(chosen) == {"ffmpeg", "libjxl", "viewer", "newstyle"}
    assert "adds libjxl.so.0.13" in chosen["libjxl"]
    assert "gone" in chosen["viewer"]
    assert "overlay changed" in chosen["newstyle"]


def test_newer_library_dep_is_pulled(tmp_path):
    base = {"core": [pkg("glib2", "2.88.0-1", files=["usr/lib/libglib-2.0.so.0", "usr/lib/libglib-2.0.so.0.8800.0"]), pkg("app", "1-1", depends=["glib2"]),
                     pkg("tzdata", "1-1"), pkg("other", "1-1", depends=["glib2"])]}
    source = {"core": [pkg("glib2", "2.88.1-1", files=["usr/lib/libglib-2.0.so.0", "usr/lib/libglib-2.0.so.0.8801.0"]), pkg("app", "2-1", depends=["glib2", "tzdata"]),
                       pkg("tzdata", "2-1"), pkg("other", "2-1", depends=["glib2"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, m = sc.resolve(s, t, ["app"])
    assert set(chosen) == {"app", "glib2"}
    assert "built against glib2 2.88.1-1, base has 2.88.0-1" in chosen["glib2"]
    assert m["tzdata"].origin == "base" and m["other"].origin == "base"


def test_newer_library_via_soname_dep_is_pulled(tmp_path):
    base = {"core": [pkg("zstd", "1.5-1", files=["usr/lib/libzstd.so.1", "usr/lib/libzstd.so.1.5.7"], provides=["libzstd.so=1-64"]), pkg("ff", "1-1", depends=["libzstd.so=1-64"])]}
    source = {"core": [pkg("zstd", "1.6-1", files=["usr/lib/libzstd.so.1", "usr/lib/libzstd.so.1.6.0"], provides=["libzstd.so=1-64"]), pkg("ff", "2-1", depends=["libzstd.so=1-64"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["ff"])
    assert set(chosen) == {"ff", "zstd"}


def test_soname_bump_reaches_revdeps_that_declare_other_sonames(tmp_path):
    base = {"extra": [pkg("libjxl", "0.12-1", files=["usr/lib/libjxl.so.0.12"]),
                      pkg("viewer", "1-1", depends=["libjxl", "libc.so=6-64"]),
                      pkg("ffmpeg", "1-1", depends=["libjxl"]), pkg("glibc", "1-1", provides=["libc.so=6-64"])]}
    source = {"extra": [pkg("libjxl", "0.13-1", files=["usr/lib/libjxl.so.0.13"]),
                        pkg("viewer", "1-2", depends=["libjxl", "libc.so=6-64"]),
                        pkg("ffmpeg", "2-1", depends=["libjxl"]), pkg("glibc", "1-1", provides=["libc.so=6-64"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["ffmpeg"])
    assert set(chosen) == {"ffmpeg", "libjxl", "viewer"}
    assert "libjxl.so.0.12 is gone" in chosen["viewer"]


def test_soname_bump_reaches_revdeps_through_provides(tmp_path):
    base = {"extra": [pkg("mesa", "1-1", files=["usr/lib/libgbm.so.1"], provides=["libgbm"]),
                      pkg("compositor", "1-1", depends=["libgbm"]), pkg("app", "1-1", depends=["mesa"])]}
    source = {"extra": [pkg("mesa", "2-1", files=["usr/lib/libgbm.so.2"], provides=["libgbm"]),
                        pkg("compositor", "1-2", depends=["libgbm"]), pkg("app", "2-1", depends=["mesa"])]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["app"])
    assert set(chosen) == {"app", "mesa", "compositor"}
    assert "links mesa" in chosen["compositor"]


def test_moved_package(tmp_path):
    base = {"extra": [pkg("a", "1-1"), pkg("helper", "1-1", "old")]}
    source = {"extra": [pkg("a", "2-1"), pkg("helper", "2-1", "a")]}
    s, t = snaps(tmp_path, base, source)
    chosen, m = sc.resolve(s, t, ["a"])
    assert set(chosen) == {"a"}
    assert m["helper"].base == "a" and m["helper"].version == "2-1"


def test_unsatisfiable_refused(tmp_path):
    s, t = snaps(tmp_path, {"core": [pkg("a", "1-1")]}, {"core": [pkg("a", "2-1", depends=["ghost"])]})
    with pytest.raises(sc.Refused, match="ghost"):
        sc.resolve(s, t, ["a"])


def test_missing_base_refused(tmp_path):
    s, t = snaps(tmp_path, {"core": [pkg("a", "1-1")]}, {"core": [pkg("a", "2-1")]})
    with pytest.raises(sc.Refused, match="not a pkgbase"):
        sc.resolve(s, t, ["zzz"])


def test_max_bases_refused(tmp_path):
    base = {"core": [pkg(f"p{i}", "1-1", depends=[f"p{i + 1}>=1"]) for i in range(5)] + [pkg("p5", "1-1")]}
    source = {"core": [pkg(f"p{i}", "2-1", depends=[f"p{i + 1}>=2"]) for i in range(5)] + [pkg("p5", "2-1")]}
    s, t = snaps(tmp_path, base, source)
    with pytest.raises(sc.Refused, match="promote the whole snapshot"):
        sc.resolve(s, t, ["p0"], max_bases=3)
    chosen, _ = sc.resolve(s, t, ["p0"], max_bases=10)
    assert len(chosen) == 6


def test_new_conflict_pulls(tmp_path):
    base = {"extra": [pkg("a", "1-1"), pkg("b", "1-1")]}
    source = {"extra": [pkg("a", "2-1", conflicts=["b<2"]), pkg("b", "2-1")]}
    s, t = snaps(tmp_path, base, source)
    chosen, _ = sc.resolve(s, t, ["a"])
    assert set(chosen) == {"a", "b"}


def fixture_cache(tmp_path):
    cache = tmp_path / "cache"
    write_snapshot(cache / "2026-11-16", {"core": [pkg("linux", "1-1"), pkg("glibc", "1-1")], "extra": [pkg("ff", "1-1", depends=["glibc"])]})
    write_snapshot(cache / "2026-11-29", {"core": [pkg("linux", "2-1"), pkg("glibc", "1-1")], "extra": [pkg("ff", "2-1", depends=["glibc"])]})
    write_snapshot(cache / "2026-11-20", {"core": [pkg("linux", "2-1"), pkg("glibc", "1-1")], "extra": [pkg("ff", "1-1", depends=["glibc"])]})
    for d in ("2026-11-16", "2026-11-29", "2026-11-20"):
        (cache / d / ".complete").write_text("")
    chan = tmp_path / "channel"
    chan.write_text("base=2026/11/16\nsource=2026/11/29\n")
    ov = tmp_path / "ov"
    ov.write_text("ff\t2026-11-29\talways-security\nlinux\t2026-11-29\talways-security\n")
    return ["--cache", str(cache), "--channel", str(chan), "--overrides", str(ov)], chan, ov


def test_build_check_and_monotonic(tmp_path, capsys):
    args, chan, ov = fixture_cache(tmp_path)
    sc.main(args + ["build", "--out", str(tmp_path / "r1")])
    man = json.loads((tmp_path / "r1" / "manifest.json").read_text())
    assert man["base"] == "2026/11/16" and man["source"] == "2026/11/29"
    assert man["packages"]["ff"]["version"] == "2-1"
    assert (tmp_path / "r1" / "date").read_text() == "2026/11/16\n"
    with tarfile.open(tmp_path / "r1" / "extra.db") as t:
        assert [m.name for m in t if m.isfile()] == ["ff-2-1/desc"]
    raw = (tmp_path / "r1" / "core.db").read_bytes()
    assert gzip.decompress(raw)
    assert (tmp_path / "r1" / "core.db.tar.gz").read_bytes() == raw
    with tarfile.open(tmp_path / "r1" / "core.files") as t:
        assert "linux-2-1/files" in t.getnames()
    sc.main(args + ["check", str(tmp_path / "r1")])
    ov.write_text("")
    sc.main(args + ["build", "--out", str(tmp_path / "r0")])
    with pytest.raises(SystemExit):
        sc.main(args + ["build", "--out", str(tmp_path / "r2"), "--prev", str(tmp_path / "r1")])
    assert "goes backwards" in capsys.readouterr().err
    assert not (tmp_path / "r2").exists()
    sc.main(args + ["build", "--out", str(tmp_path / "r2"), "--prev", str(tmp_path / "r1"), "--allow-downgrade", "ff", "--allow-downgrade", "linux"])


def test_build_is_deterministic(tmp_path):
    args, _, _ = fixture_cache(tmp_path)
    sc.main(args + ["build", "--out", str(tmp_path / "a")])
    sc.main(args + ["build", "--out", str(tmp_path / "b")])
    for f in ("core.db", "extra.db", "core.files", "extra.files"):
        assert (tmp_path / "a" / f).read_bytes() == (tmp_path / "b" / f).read_bytes()


def test_check_requires_packager_signatures(tmp_path):
    args, _, _ = fixture_cache(tmp_path)
    sc.main(args + ["build", "--out", str(tmp_path / "r")])
    db = tmp_path / "r" / "core.db"
    buf = io.BytesIO()
    with tarfile.open(db) as src, tarfile.open(fileobj=buf, mode="w:gz") as out:
        for m in src:
            data = src.extractfile(m).read() if m.isfile() else None
            if data is not None and m.name == "linux-2-1/desc":
                data = data.replace(b"%PGPSIG%\niQ==\n\n", b"")
                m.size = len(data)
            out.addfile(m, io.BytesIO(data) if data is not None else None)
    db.write_bytes(buf.getvalue())
    problems, _ = sc.check_release(tmp_path / "r")
    assert "linux: no packager signature in the db entry" in problems


def test_same(tmp_path):
    args, _, ov = fixture_cache(tmp_path)
    sc.main(args + ["build", "--out", str(tmp_path / "a")])
    sc.main(args + ["build", "--out", str(tmp_path / "b")])
    with pytest.raises(SystemExit) as e:
        sc.main(args + ["same", str(tmp_path / "a"), str(tmp_path / "b")])
    assert e.value.code == 0
    ov.write_text("linux\t2026-11-29\talways-security\n")
    sc.main(args + ["build", "--out", str(tmp_path / "c")])
    with pytest.raises(SystemExit) as e:
        sc.main(args + ["same", str(tmp_path / "a"), str(tmp_path / "c")])
    assert e.value.code == 1


def test_check_detects_tamper(tmp_path):
    args, _, _ = fixture_cache(tmp_path)
    sc.main(args + ["build", "--out", str(tmp_path / "r")])
    (tmp_path / "r" / "extra.db").write_bytes(b"x")
    with pytest.raises((SystemExit, tarfile.TarError, OSError)):
        sc.main(args + ["check", str(tmp_path / "r")])


def test_prune(tmp_path, capsys):
    args, chan, ov = fixture_cache(tmp_path)
    sc.main(args + ["prune", "2026/11/20"])
    out = capsys.readouterr().out
    assert "drop\tlinux" in out and "keep\tff" in out
    assert sc.read_overrides(ov).keys() == {"ff"}
    assert sc.read_channel(chan) == {"base": "2026/11/20", "source": "2026/11/29"}
    with pytest.raises(SystemExit):
        sc.main(args + ["prune", "2026/11/16"])
    chan.write_text("base=2026/11/16\nsource=2026/11/29\n")
    ov.write_text("linux\t2026-11-29\talways-security\n")
    sc.main(args + ["prune", "2026/11/20"])
    assert sc.read_channel(chan) == {"base": "2026/11/20"}
    assert ov.read_text() == ""
    chan.write_text("base=2026/11/20\nsource=2026/11/29\n")
    ov.write_text("ff\t2026-11-29\talways-security\n")
    sc.main(args + ["prune", "2026/11/29"])
    assert sc.read_channel(chan) == {"base": "2026/11/29"}
    assert sc.read_overrides(ov) == {}


def test_channel_validation(tmp_path):
    p = tmp_path / "c"
    p.write_text("base=2026/11/29\nsource=2026/11/16\n")
    with pytest.raises(sc.Refused):
        sc.read_channel(p)
    p.write_text("base=latest\n")
    with pytest.raises(sc.Refused):
        sc.read_channel(p)


def test_propose(tmp_path, capsys):
    args, chan, ov = fixture_cache(tmp_path)
    ov.write_text("")
    g = tmp_path / "globs"
    g.write_text("linux\n")
    tracker = tmp_path / "tracker.json"
    tracker.write_text(json.dumps([{"name": "AVG-1", "packages": ["ff"], "fixed": "2-1", "status": "Fixed"}]))
    sc.main(args + ["propose", "--always", str(g), "--tracker", str(tracker), "--write"])
    out = capsys.readouterr().out
    assert "new\tlinux\talways-security" in out and "new\tff\ttracker AVG-1" in out
    assert set(sc.read_overrides(ov)) == {"ff", "linux"}


def test_propose_advances_source_with_known_overrides(tmp_path, capsys):
    args, chan, ov = fixture_cache(tmp_path)
    chan.write_text("base=2026/11/16\nsource=2026/11/20\n")
    ov.write_text("linux\t2026-11-20\talways-security\n")
    g = tmp_path / "globs"
    g.write_text("linux\n")
    sc.main(args + ["propose", "--source", "2026/11/29", "--always", str(g), "--write"])
    assert "have\tlinux" in capsys.readouterr().out
    assert sc.read_channel(chan) == {"base": "2026/11/16", "source": "2026/11/29"}
    assert set(sc.read_overrides(ov)) == {"linux"}


def test_propose_without_tracker(tmp_path, capsys):
    args, chan, ov = fixture_cache(tmp_path)
    ov.write_text("")
    g = tmp_path / "globs"
    g.write_text("linux\n")
    bad = tmp_path / "bad.json"
    bad.write_text("{}")
    for spec in (str(tmp_path / "missing.json"), str(bad), "http://127.0.0.1:9/all.json"):
        sc.main(args + ["propose", "--always", str(g), "--tracker", spec])
        cap = capsys.readouterr()
        assert "unavailable" in cap.err and "new\tlinux" in cap.out


def test_propose_skips_malformed_advisories(tmp_path, capsys):
    args, chan, ov = fixture_cache(tmp_path)
    ov.write_text("")
    g = tmp_path / "globs"
    g.write_text("linux\n")
    tracker = tmp_path / "tracker.json"
    tracker.write_text(json.dumps([
        {"name": "AVG-1", "packages": None, "fixed": "2-1", "status": "Fixed"},
        {"name": "AVG-2", "packages": ["ff"], "fixed": 2, "status": "Fixed"},
        {"name": "AVG-3", "packages": [None, 5], "fixed": "2-1", "status": "Fixed"},
    ]))
    sc.main(args + ["propose", "--always", str(g), "--tracker", str(tracker)])
    out = capsys.readouterr().out
    assert "new\tlinux" in out and "AVG" not in out


def test_issuer():
    fpr = bytes(range(1, 21))
    sub = bytes([22, 33, 4]) + fpr
    body = bytes([4, 0, 22, 8]) + len(sub).to_bytes(2, "big") + sub + b"\0\0"
    pkt = bytes([0x88, len(body)]) + body
    assert sc.issuer(base64.b64encode(pkt).decode()) == fpr.hex().upper()
    assert sc.issuer(base64.b64encode(bytes([0xC2, len(body)]) + body).decode()) == fpr.hex().upper()
    assert sc.issuer("") is None


def test_serve_routes():
    assert serve.route("/stable/core/os/x86_64/core.db", "R") == (200, Path("R/core.db"))
    assert serve.route("/stable/extra/os/x86_64/extra.files.tar.gz.sig", "R") == (200, Path("R/extra.files.tar.gz.sig"))
    assert serve.route("/stable/core/os/x86_64/manifest.json", "R")[0] == 404
    assert serve.route("/stable/core/os/x86_64/Bad-1-1-x86_64.pkg.tar.zst", "R")[0] == 404
    assert serve.route("/stable/date", "R") == (200, Path("R/date"))
    assert serve.route("/stable/core/os/x86_64/linux-7.3.6.arch1-1-x86_64.pkg.tar.zst", "R") == (302, "https://archive.archlinux.org/packages/l/linux/linux-7.3.6.arch1-1-x86_64.pkg.tar.zst")
    assert serve.route("/stable/extra/os/x86_64/firefox-i18n-de-161.0-1-any.pkg.tar.zst.sig", "R")[1].endswith("/packages/f/firefox-i18n-de/firefox-i18n-de-161.0-1-any.pkg.tar.zst.sig")
    assert serve.route("/stable/core/os/x86_64/../../etc/passwd", "R")[0] == 404
