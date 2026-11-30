#!/usr/bin/env python3
import argparse
import json
import os
import re
import subprocess
import sys
import tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
ZMM = re.compile(r"%zmm\d+")
EVEX_REG = re.compile(r"%[xyz]mm(1[6-9]|2\d|3[01])\b")
MASK = re.compile(r"\{%k[1-7]\}|%k[0-7]\b")
YMM = re.compile(r"%ymm\d+")
VEX = re.compile(r"^v[a-z0-9]+$")


def read_packages(path):
    out = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            base, _, names = line.partition(":")
            names = names.split() or [base.strip()]
            out[base.strip()] = names
    return out


def parse_desc(text):
    fields = {}
    key = None
    for line in text.splitlines():
        if line.startswith("%") and line.endswith("%"):
            key = line.strip("%")
            fields[key] = []
        elif line and key:
            fields[key].append(line)
    return fields


def read_db(path):
    pkgs = {}
    with tarfile.open(path, "r:*") as t:
        for m in t:
            if not m.isfile() or not m.name.endswith("/desc"):
                continue
            d = parse_desc(t.extractfile(m).read().decode())
            name = d.get("NAME", [""])[0]
            if not name:
                continue
            pkgs[name] = {"version": d.get("VERSION", [""])[0], "base": d.get("BASE", [name])[0],
                          "repo": os.path.basename(path).split(".")[0]}
    return pkgs


def read_dbs(paths):
    pkgs = {}
    for p in paths:
        for name, info in read_db(p).items():
            pkgs.setdefault(name, info)
    return pkgs


def plan(curated, channels):
    builds = {}
    overlays = {}
    for base, names in curated.items():
        for name in names:
            for channel in ("stable", "rolling"):
                info = channels.get(channel, {}).get(name)
                if not info:
                    continue
                if info["base"] != base:
                    raise ValueError(f"{name} is built from {info['base']}, not {base}")
                overlays.setdefault(name, {})[info["version"]] = channel
                key = (base, info["version"])
                builds.setdefault(key, channel)
    out = [{"pkgbase": b, "version": v, "channel": c} for (b, v), c in sorted(builds.items())]
    return {"builds": out, "overlays": {n: sorted(v) for n, v in sorted(overlays.items())}}


def isa_counts(disasm):
    c = {"instructions": 0, "vex": 0, "ymm": 0, "zmm": 0, "evex_regs": 0, "mask": 0}
    for line in disasm.splitlines():
        parts = line.split("\t")
        if len(parts) < 2 or not re.match(r"^\s*[0-9a-f]+:$", parts[0]):
            continue
        ins = parts[-1].strip()
        if not ins or ins.startswith("("):
            continue
        c["instructions"] += 1
        mnem = ins.split()[0]
        if VEX.match(mnem):
            c["vex"] += 1
        if YMM.search(ins):
            c["ymm"] += 1
        if ZMM.search(ins):
            c["zmm"] += 1
        if EVEX_REG.search(ins):
            c["evex_regs"] += 1
        if MASK.search(ins):
            c["mask"] += 1
    c["avx512"] = c["zmm"] + c["evex_regs"] + c["mask"]
    return c


def isa_of(path):
    out = subprocess.run(["objdump", "-d", "--no-show-raw-insn", "-M", "att", path],
                         capture_output=True, text=True, check=True).stdout
    return isa_counts(out)


def check_isa(level, counts, generic):
    if level == "v3" and counts["avx512"] > generic["avx512"]:
        return f"the v3 build uses {counts['avx512']} AVX-512 instructions, generic {generic['avx512']}"
    return ""


def dynamic(path):
    syms = subprocess.run(["nm", "-D", "--defined-only", "--format=posix", path],
                          capture_output=True, text=True, check=True).stdout
    needed = subprocess.run(["readelf", "-d", path], capture_output=True, text=True, check=True).stdout
    return ({l.split()[0] for l in syms.splitlines() if l.strip()},
            set(re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", needed)))


def compare_abi(official, rebuilt):
    osyms, oneed = official
    rsyms, rneed = rebuilt
    problems = []
    missing = sorted(osyms - rsyms)
    if missing:
        problems.append(f"{len(missing)} exported symbols missing: {' '.join(missing[:8])}")
    extra = sorted(rneed - oneed)
    if extra:
        problems.append(f"needs libraries the Arch build does not: {' '.join(extra)}")
    return problems


def cmd_plan(a):
    curated = read_packages(a.packages)
    channels = {}
    if a.stable:
        channels["stable"] = read_dbs(a.stable)
    if a.rolling:
        channels["rolling"] = read_dbs(a.rolling)
    p = plan(curated, channels)
    if a.json:
        print(json.dumps(p, indent=1))
    else:
        for b in p["builds"]:
            print(b["channel"], b["pkgbase"], b["version"])


def cmd_isa(a):
    base = isa_of(a.generic) if a.generic else None
    rc = 0
    for f in a.files:
        c = isa_of(f)
        line = f"{f}: " + " ".join(f"{k}={v}" for k, v in c.items())
        if base and a.level:
            err = check_isa(a.level, c, base)
            if err:
                line += f"  FAIL {err}"
                rc = 1
        print(line)
    return rc


def cmd_abi(a):
    problems = compare_abi(dynamic(a.official), dynamic(a.rebuilt))
    for p in problems:
        print(f"{a.rebuilt}: {p}")
    return 1 if problems else 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="marchctl")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan", help="which exact versions to build, from the served repo databases")
    p.add_argument("--packages", default=os.path.join(HERE, "packages"))
    p.add_argument("--stable", nargs="*", default=[])
    p.add_argument("--rolling", nargs="*", default=[])
    p.add_argument("--json", action="store_true")
    p.set_defaults(fn=cmd_plan)
    p = sub.add_parser("isa", help="count AVX2 and AVX-512 instructions")
    p.add_argument("--generic")
    p.add_argument("--level", choices=["v3", "v4"])
    p.add_argument("files", nargs="+")
    p.set_defaults(fn=cmd_isa)
    p = sub.add_parser("abi", help="a rebuild must export what the Arch build does and need nothing more")
    p.add_argument("official")
    p.add_argument("rebuilt")
    p.set_defaults(fn=cmd_abi)
    a = ap.parse_args(argv)
    return a.fn(a) or 0


if __name__ == "__main__":
    sys.exit(main())
