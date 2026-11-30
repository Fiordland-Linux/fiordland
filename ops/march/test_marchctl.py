import io
import os
import sys
import tarfile

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import marchctl


def make_db(path, pkgs):
    with tarfile.open(path, "w:gz") as t:
        for name, ver, base in pkgs:
            data = f"%FILENAME%\n{name}-{ver}-x86_64.pkg.tar.zst\n\n%NAME%\n{name}\n\n%BASE%\n{base}\n\n%VERSION%\n{ver}\n\n".encode()
            info = tarfile.TarInfo(f"{name}-{ver}/desc")
            info.size = len(data)
            t.addfile(info, io.BytesIO(data))
    return str(path)


def test_read_db(tmp_path):
    db = make_db(tmp_path / "core.db", [("zstd", "1.6.0-1", "zstd"), ("lz4", "1:1.11.1-1", "lz4")])
    pkgs = marchctl.read_db(db)
    assert pkgs["lz4"] == {"version": "1:1.11.1-1", "base": "lz4", "repo": "core"}


def test_first_db_wins_like_pacman(tmp_path):
    a = make_db(tmp_path / "core.db", [("zstd", "1.6.0-1", "zstd")])
    b = make_db(tmp_path / "extra.db", [("zstd", "9.9-1", "zstd")])
    assert marchctl.read_dbs([a, b])["zstd"]["version"] == "1.6.0-1"


def test_plan_builds_each_version_once_in_the_oldest_channel():
    curated = {"zstd": ["zstd"], "sqlite": ["sqlite"], "xz": ["xz"]}
    stable = {"zstd": {"version": "1.5.7-2", "base": "zstd"}, "sqlite": {"version": "3.54.1-1", "base": "sqlite"}}
    rolling = {"zstd": {"version": "1.6.0-1", "base": "zstd"}, "sqlite": {"version": "3.54.1-1", "base": "sqlite"},
               "xz": {"version": "5.8.4-1", "base": "xz"}}
    p = marchctl.plan(curated, {"stable": stable, "rolling": rolling})
    assert p["builds"] == [
        {"pkgbase": "sqlite", "version": "3.54.1-1", "channel": "stable"},
        {"pkgbase": "xz", "version": "5.8.4-1", "channel": "rolling"},
        {"pkgbase": "zstd", "version": "1.5.7-2", "channel": "stable"},
        {"pkgbase": "zstd", "version": "1.6.0-1", "channel": "rolling"},
    ]
    assert p["overlays"]["zstd"] == ["1.5.7-2", "1.6.0-1"]
    assert p["overlays"]["sqlite"] == ["3.54.1-1"]


def test_plan_rejects_a_pkgname_from_another_base():
    with pytest.raises(ValueError):
        marchctl.plan({"zstd": ["zstd"]}, {"rolling": {"zstd": {"version": "1-1", "base": "other"}}})


def test_read_packages(tmp_path):
    f = tmp_path / "packages"
    f.write_text("zstd\nsqlite: sqlite\n\nlibjpeg-turbo: libjpeg-turbo\n")
    assert marchctl.read_packages(str(f)) == {"zstd": ["zstd"], "sqlite": ["sqlite"], "libjpeg-turbo": ["libjpeg-turbo"]}


def test_curated_list_parses():
    curated = marchctl.read_packages(os.path.join(os.path.dirname(marchctl.__file__), "packages"))
    assert curated and all(curated.values())
    assert "glibc" not in curated and "gcc" not in curated


DISASM = """
0000000000001000 <f>:
    1000:\tvpaddd %ymm1,%ymm2,%ymm3
    1004:\tvpaddd %zmm1,%zmm2,%zmm3
    1008:\tvmovdqu64 %xmm17,(%rax)
    100c:\tkmovw %k1,%eax
    1010:\tvpaddd %zmm1,%zmm2,%zmm3{%k2}
    1014:\tmov %rax,%rbx
    1018:\t(bad)
"""


def test_isa_counts():
    c = marchctl.isa_counts(DISASM)
    assert c["instructions"] == 6
    assert c["ymm"] == 1 and c["zmm"] == 2 and c["evex_regs"] == 1 and c["mask"] == 2
    assert c["vex"] == 4


def test_check_isa_flags_avx512_in_v3():
    g = {"avx512": 0}
    assert marchctl.check_isa("v3", {"avx512": 3}, g)
    assert marchctl.check_isa("v3", {"avx512": 0}, g) == ""
    assert marchctl.check_isa("v4", {"avx512": 300}, g) == ""


def test_compare_abi():
    assert marchctl.compare_abi(({"a", "b"}, {"libc.so.6"}), ({"a", "b", "c"}, {"libc.so.6"})) == []
    p = marchctl.compare_abi(({"a", "b"}, {"libc.so.6"}), ({"a"}, {"libc.so.6", "libm.so.6"}))
    assert len(p) == 2 and "b" in p[0] and "libm.so.6" in p[1]
