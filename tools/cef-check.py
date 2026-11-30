#!/usr/bin/env python3
import argparse
import json
import re
import sys
import urllib.request

INDEX_URL = "https://cef-builds.spotifycdn.com/index.json"
DEFAULT_PKGBUILD = "packages/aur/linux-wallpaperengine/PKGBUILD"
CEF_RE = re.compile(r"^_cef=(\S+)\s*$", re.M)
CHROMIUM_RE = re.compile(r"\+chromium-(\d+)\.(\d+)\.(\d+)\.(\d+)$")
SHA_RE = re.compile(r"'([0-9a-f]{64}|SKIP)'")


def chromium_of(cef_version):
    m = CHROMIUM_RE.search(cef_version)
    if not m:
        raise ValueError(f"cannot read a chromium version from {cef_version!r}")
    return tuple(int(p) for p in m.groups())


def pinned(pkgbuild_text):
    m = CEF_RE.search(pkgbuild_text)
    if not m:
        raise ValueError("no _cef= line in the PKGBUILD")
    return m.group(1)


def pinned_checksum(pkgbuild_text, cef_version):
    sources = re.search(r"^source=\((.*?)\)\n", pkgbuild_text, re.M | re.S)
    sums = re.search(r"^sha256sums=\((.*?)\)\n", pkgbuild_text, re.M | re.S)
    if not sources or not sums:
        raise ValueError("no source or sha256sums array in the PKGBUILD")
    entries = re.findall(r'"([^"]*)"', sources.group(1))
    values = SHA_RE.findall(sums.group(1))
    for i, entry in enumerate(entries):
        if "cef_binary_" in entry and i < len(values):
            return values[i]
    raise ValueError("the CEF tarball is not in the PKGBUILD sources")


def stable_builds(index):
    out = []
    for v in index.get("linux64", {}).get("versions", []):
        if v.get("channel") != "stable":
            continue
        if not any(f.get("type") == "minimal" for f in v.get("files", [])):
            continue
        try:
            out.append((chromium_of(v["cef_version"]), v["cef_version"]))
        except (KeyError, ValueError):
            continue
    out.sort()
    return out


def load_index(source):
    if source.startswith(("http://", "https://")):
        req = urllib.request.Request(source, headers={"User-Agent": "fiordland-cef-check"})
        with urllib.request.urlopen(req, timeout=120) as r:
            return json.load(r)
    with open(source, encoding="utf-8") as f:
        return json.load(f)


def check(pkgbuild_text, index, max_behind):
    problems = []
    notes = []
    cef = pinned(pkgbuild_text)
    mine = chromium_of(cef)
    builds = stable_builds(index)
    if not builds:
        return ["the CEF index lists no stable linux64 minimal builds"], notes
    latest_chromium, latest_cef = builds[-1]
    behind = latest_chromium[0] - mine[0]
    notes.append(f"pinned {cef} (chromium {'.'.join(map(str, mine))})")
    notes.append(f"latest stable {latest_cef} (chromium {'.'.join(map(str, latest_chromium))})")
    if not any(c == cef for _, c in builds):
        problems.append(f"{cef} is not a stable linux64 minimal build in the CEF index")
    if behind > max_behind:
        problems.append(
            f"pinned chromium {mine[0]} is {behind} major versions behind stable {latest_chromium[0]}"
            f" (limit {max_behind})"
        )
    elif behind > 0:
        notes.append(f"WARNING: pinned chromium {mine[0]} is {behind} major version behind stable {latest_chromium[0]}")
    try:
        if pinned_checksum(pkgbuild_text, cef) == "SKIP":
            problems.append("the CEF tarball checksum in the PKGBUILD is SKIP")
    except ValueError as e:
        problems.append(str(e))
    return problems, notes


def main(argv=None):
    ap = argparse.ArgumentParser(description="Fail when the pinned CEF falls behind Chromium stable")
    ap.add_argument("--pkgbuild", default=DEFAULT_PKGBUILD)
    ap.add_argument("--index", default=INDEX_URL)
    ap.add_argument("--max-behind", type=int, default=1)
    args = ap.parse_args(argv)
    try:
        with open(args.pkgbuild, encoding="utf-8") as f:
            text = f.read()
        index = load_index(args.index)
        problems, notes = check(text, index, args.max_behind)
    except (OSError, ValueError, json.JSONDecodeError) as e:
        print(f"FAIL cef: {e}", file=sys.stderr)
        return 1
    for n in notes:
        print(n)
    for p in problems:
        print(f"FAIL cef: {p}", file=sys.stderr)
    if not problems:
        print("ok cef")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
