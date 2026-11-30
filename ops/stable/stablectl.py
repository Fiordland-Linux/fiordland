#!/usr/bin/env python3
import argparse
import base64
import fnmatch
import gzip
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request
from pathlib import Path

REPOS = ("core", "extra", "multilib")
ARCHIVE = "https://archive.archlinux.org"
TRACKER = "https://security.archlinux.org/issues/all.json"
DATE_RE = re.compile(r"^\d{4}/\d{2}/\d{2}$")
LIB_RE = re.compile(r"^usr/lib(32)?/[^/]+\.so\.\d[^/]*$")
NAME_RE = re.compile(r"^[a-z0-9@_+][a-z0-9@._+-]*$")
HERE = Path(__file__).resolve().parent


class Refused(Exception):
    pass


def _segcmp(a, b):
    if a == b:
        return 0
    i = j = 0
    pi = pj = 0
    while i < len(a) and j < len(b):
        while i < len(a) and not a[i].isalnum():
            i += 1
        while j < len(b) and not b[j].isalnum():
            j += 1
        if i >= len(a) or j >= len(b):
            break
        if (i - pi) != (j - pj):
            return -1 if (i - pi) < (j - pj) else 1
        pi, pj = i, j
        if a[pi].isdigit():
            while pi < len(a) and a[pi].isdigit():
                pi += 1
            while pj < len(b) and b[pj].isdigit():
                pj += 1
            isnum = True
        else:
            while pi < len(a) and a[pi].isalpha():
                pi += 1
            while pj < len(b) and b[pj].isalpha():
                pj += 1
            isnum = False
        s1, s2 = a[i:pi], b[j:pj]
        if not s2:
            return 1 if isnum else -1
        if isnum:
            s1 = s1.lstrip("0")
            s2 = s2.lstrip("0")
            if len(s1) != len(s2):
                return 1 if len(s1) > len(s2) else -1
        if s1 != s2:
            return -1 if s1 < s2 else 1
        i, j = pi, pj
    rest1, rest2 = a[i:], b[j:]
    if not rest1 and not rest2:
        return 0
    if (not rest1 and not rest2[:1].isalpha()) or rest1[:1].isalpha():
        return -1
    return 1


def _evr(v):
    m = re.match(r"^(\d*):", v)
    if m:
        epoch, rest = m.group(1) or "0", v[m.end():]
    else:
        epoch, rest = "0", v
    if "-" in rest:
        ver, rel = rest.rsplit("-", 1)
    else:
        ver, rel = rest, None
    return epoch, ver, rel


def vercmp(a, b):
    if a == b:
        return 0
    e1, v1, r1 = _evr(a)
    e2, v2, r2 = _evr(b)
    ret = _segcmp(e1, e2)
    if ret == 0:
        ret = _segcmp(v1, v2)
        if ret == 0 and r1 is not None and r2 is not None:
            ret = _segcmp(r1, r2)
    return ret


def parse_dep(s):
    for op in (">=", "<=", "=", "<", ">"):
        k = s.find(op)
        if k > 0:
            return s[:k], op, s[k + len(op):]
    return s, None, None


def version_ok(have, op, want):
    if op is None:
        return True
    c = vercmp(have, want)
    return {"=": c == 0, ">=": c >= 0, "<=": c <= 0, ">": c > 0, "<": c < 0}[op]


class Pkg:
    __slots__ = ("name", "base", "version", "repo", "fields", "raw", "dirs", "libs", "origin")

    def __init__(self, raw, repo):
        self.raw = raw
        self.repo = repo
        self.fields = parse_desc(raw.decode())
        self.name = self.fields["NAME"][0]
        self.version = self.fields["VERSION"][0]
        self.base = self.fields.get("BASE", [self.name])[0]
        self.dirs = frozenset()
        self.libs = frozenset()
        self.origin = None

    def list(self, key):
        return self.fields.get(key, [])

    @property
    def entry(self):
        return f"{self.name}-{self.version}"

    @property
    def filename(self):
        return self.fields["FILENAME"][0]

    def provides_dep(self, name, op, want):
        if self.name == name and version_ok(self.version, op, want):
            return True
        for p in self.list("PROVIDES"):
            pn, pop, pv = parse_dep(p)
            if pn != name:
                continue
            if op is None:
                return True
            if pop == "=" and version_ok(pv, op, want):
                return True
        return False


def parse_desc(text):
    fields = {}
    key = None
    for line in text.split("\n"):
        if line.startswith("%") and line.endswith("%") and len(line) > 2:
            key = line[1:-1]
            fields[key] = []
        elif line == "":
            key = None
        elif key is not None:
            fields[key].append(line)
    return fields


def read_db(path, repo):
    pkgs = {}
    with tarfile.open(path, "r:*") as t:
        for m in t:
            if not m.isfile() or not m.name.endswith("/desc"):
                continue
            p = Pkg(t.extractfile(m).read(), repo)
            if p.entry != m.name[:-5]:
                raise Refused(f"{path}: entry {m.name} does not match {p.entry}")
            pkgs[p.name] = p
    return pkgs


def read_files_info(path):
    info = {}
    with tarfile.open(path, "r:*") as t:
        for m in t:
            if not m.isfile() or not m.name.endswith("/files"):
                continue
            dirs, libs = [], []
            for line in t.extractfile(m).read().decode(errors="replace").split("\n"):
                if line.endswith("/"):
                    dirs.append(line)
                elif LIB_RE.match(line):
                    libs.append(line)
            info[m.name[:-6]] = (frozenset(dirs), frozenset(libs))
    return info


class Snapshot:
    def __init__(self, root, with_files=True):
        self.root = Path(root)
        self.pkgs = {}
        for repo in REPOS:
            db = self.root / f"{repo}.db"
            if not db.exists():
                raise Refused(f"missing {db}, run fetch first")
            got = read_db(db, repo)
            dup = set(got) & set(self.pkgs)
            if dup:
                raise Refused(f"{self.root}: {sorted(dup)[:5]} in more than one repo")
            self.pkgs.update(got)
            if with_files:
                info = read_files_info(self.root / f"{repo}.files")
                for p in got.values():
                    p.dirs, p.libs = info.get(p.entry, (frozenset(), frozenset()))
        self.bases = {}
        for p in self.pkgs.values():
            self.bases.setdefault(p.base, []).append(p.name)

    def base_version(self, base):
        names = self.bases.get(base)
        return self.pkgs[names[0]].version if names else None


class Index:
    def __init__(self, pkgs):
        self.by = {}
        for p in pkgs.values():
            self.by.setdefault(p.name, []).append(p)
            for pr in p.list("PROVIDES"):
                n = parse_dep(pr)[0]
                if n != p.name:
                    self.by.setdefault(n, []).append(p)

    def satisfiers(self, dep):
        name, op, want = parse_dep(dep)
        return [p for p in self.by.get(name, []) if p.provides_dep(name, op, want)]


def sonames(pkgs):
    stems = {}
    for p in pkgs:
        for x in p.libs:
            leaf = x.rsplit("/", 1)[-1]
            stem, _, ver = leaf.partition(".so.")
            stems.setdefault(stem, []).append((ver.count("."), leaf))
    out = set()
    for files in stems.values():
        low = min(n for n, _ in files)
        out.update(leaf for n, leaf in files if n == low)
    return out


def short_version(v):
    ver = _evr(v)[1]
    parts = re.findall(r"\d+", ver)
    return ".".join(parts[:2]) if len(parts) >= 2 else None


def broken_deps(pkgs, index=None):
    index = index or Index(pkgs)
    out = set()
    for p in pkgs.values():
        for d in p.list("DEPENDS"):
            if not index.satisfiers(d):
                out.add((p.name, d))
    return out


def conflict_pairs(pkgs, names, index=None):
    index = index or Index(pkgs)
    out = set()
    for n in names:
        p = pkgs.get(n)
        if not p:
            continue
        repl = {parse_dep(r)[0] for r in p.list("REPLACES")}
        for c in p.list("CONFLICTS"):
            for q in index.satisfiers(c):
                if q.name != p.name and q.name not in repl:
                    out.add(tuple(sorted((p.name, q.name))))
    return out


def merge(snap, src, bases):
    m = {}
    drop = set()
    for b in bases:
        drop.update(snap.bases.get(b, []))
    for n, p in snap.pkgs.items():
        if n not in drop:
            p.origin = "base"
            m[n] = p
    for b in sorted(bases):
        for n in src.bases.get(b, []):
            p = src.pkgs[n]
            p.origin = "source"
            m[n] = p
    return m


def resolve(snap, src, requested, max_bases=200, log=None):
    log = log if log is not None else []
    for b in requested:
        if b not in src.bases:
            raise Refused(f"{b}: not a pkgbase in the source snapshot")
    chosen = {}
    for b in requested:
        sv, tv = snap.base_version(b), src.base_version(b)
        if sv is not None and vercmp(tv, sv) <= 0:
            log.append(f"skip {b}: source {tv} is not newer than base {sv}")
            continue
        chosen[b] = "requested"
    base_broken = broken_deps(snap.pkgs)
    src_idx = Index(src.pkgs)
    base_conf = conflict_pairs(snap.pkgs, snap.pkgs)
    owners = {}
    revdeps = {}
    for q in snap.pkgs.values():
        for d in q.dirs:
            owners.setdefault(d, []).append(q)
        for d in q.list("DEPENDS"):
            revdeps.setdefault(parse_dep(d)[0], []).append(q)

    def add(b, why):
        if b in chosen:
            return False
        if b not in src.bases:
            raise Refused(f"{why}: {b} is not in the source snapshot")
        sv, tv = snap.base_version(b), src.base_version(b)
        if sv is not None and vercmp(tv, sv) < 0:
            raise Refused(f"{why}: source {b} {tv} is older than base {sv}")
        chosen[b] = why
        return True

    def newer(q):
        tv = src.base_version(q.base)
        return tv is not None and vercmp(tv, q.version) > 0

    def pull(q, why):
        return newer(q) and add(q.base, why)

    soname_cache = {}

    def soname_change(b):
        if b not in soname_cache:
            old = sonames(snap.pkgs[n] for n in snap.bases.get(b, []))
            new = sonames(src.pkgs[n] for n in src.bases.get(b, []))
            soname_cache[b] = (old - new, new - old)
        return soname_cache[b]

    def moved():
        grew = False
        for b in sorted(chosen):
            for n in src.bases[b]:
                other = snap.pkgs.get(n)
                if other and other.base != b and other.base in src.bases:
                    grew |= add(other.base, f"{n} moved from {other.base} to {b}")
            for n in snap.bases.get(b, []):
                if n not in src.bases[b] and n in src.pkgs and src.pkgs[n].base != b:
                    grew |= add(src.pkgs[n].base, f"{n} moved from {b} to {src.pkgs[n].base}")
        return grew

    def forward(m, idx):
        grew = False
        for b in sorted(chosen):
            for n in src.bases[b]:
                for d in src.pkgs[n].list("DEPENDS"):
                    dn = parse_dep(d)[0]
                    sats = idx.satisfiers(d)
                    if not sats:
                        cands = src_idx.satisfiers(d)
                        if not cands:
                            raise Refused(f"{n} needs {d}, which nothing in the source snapshot provides")
                        pick = sorted(cands, key=lambda q: (q.name != dn, q.base not in chosen, q.name))[0]
                        grew |= add(pick.base, f"{n} needs {d}")
                        continue
                    for q in sats:
                        if q.origin != "base" or not newer(q) or not (q.name == dn or ".so" in dn or len(sats) == 1):
                            continue
                        added = soname_change(q.base)[1]
                        tv = src.base_version(q.base)
                        if added:
                            grew |= add(q.base, f"{n} was built against {q.base} {tv}, which adds {sorted(added)[0]}")
                        elif q.libs:
                            grew |= add(q.base, f"{n} was built against {q.base} {tv}, base has {q.version}")
        return grew

    def broken(m, idx):
        grew = False
        for pn, d in sorted(broken_deps(m, idx) - base_broken):
            p = m[pn]
            if p.origin == "base" and newer(p):
                grew |= add(p.base, f"{pn} needs {d}, which the overlay changed")
                continue
            raise Refused(f"{pn} {p.version} needs {d}, which nothing in the overlay provides")
        return grew

    def reverse(m):
        grew = False
        kept = {x.rsplit("/", 1)[-1] for p in m.values() for x in p.libs}
        for b in sorted(chosen):
            old = [snap.pkgs[n] for n in snap.bases.get(b, [])]
            if not old:
                continue
            new = [src.pkgs[n] for n in src.bases[b]]
            kept_dirs = set().union(*(p.dirs for p in new))
            mm = short_version(old[0].version)
            gone = {d for d in set().union(*(p.dirs for p in old)) - kept_dirs if mm and mm in d.rstrip("/").rsplit("/", 1)[-1]}
            gone = {d for d in gone if d.rstrip("/").rsplit("/", 1)[0] + "/" not in gone}
            tv = src.base_version(b)
            for g in sorted(gone):
                for q in owners.get(g, []):
                    if q.base != b and m.get(q.name) is q:
                        grew |= pull(q, f"{q.name} installs into {g}, which {b} {tv} no longer ships")
            gone_libs = soname_change(b)[0] - kept
            if not gone_libs:
                continue
            lib = sorted(gone_libs)[0]
            keys = sorted({p.name for p in old} | {parse_dep(x)[0] for p in old for x in p.list("PROVIDES")})
            for n in keys:
                for q in revdeps.get(n, []):
                    if q.base != b and m.get(q.name) is q:
                        grew |= pull(q, f"{q.name} links {b}, whose {lib} is gone in {tv}")
        return grew

    def conflicts(m, idx):
        grew = False
        over = [n for n, p in m.items() if p.origin == "source"]
        nc = conflict_pairs(m, over, idx) - base_conf
        for a, c in sorted(nc):
            for n in (a, c):
                p = m[n]
                if p.origin == "base" and newer(p):
                    grew |= add(p.base, f"{n} conflicts with the overlay's {c if n == a else a}")
        if grew:
            return True
        arch = conflict_pairs(src.pkgs, [x for pair in nc for x in pair], src_idx)
        for pair in sorted(nc - arch):
            raise Refused(f"{pair[0]} and {pair[1]} conflict in the overlay but not in Arch")
        return False

    while True:
        if len(chosen) > max_bases:
            raise Refused(f"closure passed {max_bases} pkgbases ({len(chosen)}), promote the whole snapshot instead")
        if moved():
            continue
        m = merge(snap, src, chosen)
        idx = Index(m)
        if forward(m, idx) or broken(m, idx) or reverse(m) or conflicts(m, idx):
            continue
        return chosen, m


def issuer(sig_b64):
    try:
        data = base64.b64decode(sig_b64)
    except ValueError:
        return None
    if not data:
        return None
    tag = data[0]
    if tag & 0x40:
        i = 1
        l0 = data[i]
        if l0 < 192:
            i += 1
        elif l0 < 224:
            i += 2
        else:
            i += 5
    else:
        lt = tag & 3
        i = 1 + {0: 1, 1: 2, 2: 4}.get(lt, 0)
    body = data[i:]
    if not body:
        return None
    ver = body[0]
    if ver == 4:
        hl = int.from_bytes(body[4:6], "big")
        sub = body[6:6 + hl]
    elif ver == 6:
        hl = int.from_bytes(body[4:8], "big")
        sub = body[8:8 + hl]
    else:
        return None
    k = 0
    while k < len(sub):
        l0 = sub[k]
        if l0 < 192:
            ln, k = l0, k + 1
        elif l0 < 255:
            ln, k = ((l0 - 192) << 8) + sub[k + 1] + 192, k + 2
        else:
            ln, k = int.from_bytes(sub[k + 1:k + 5], "big"), k + 5
        if ln == 0:
            break
        st = sub[k] & 0x7F
        if st == 33:
            return sub[k + 2:k + ln].hex().upper()
        k += ln
    return None


def cache_dir(cache, date):
    return Path(cache) / date.replace("/", "-")


def fetch(cache, date):
    if not DATE_RE.match(date):
        raise Refused(f"bad date {date}, want YYYY/MM/DD")
    d = cache_dir(cache, date)
    if (d / ".complete").exists():
        return d
    tmp = Path(tempfile.mkdtemp(prefix=".fetch-", dir=cache))
    try:
        for repo in REPOS:
            for ext in ("db", "files"):
                url = f"{ARCHIVE}/repos/{date}/{repo}/os/x86_64/{repo}.{ext}"
                with urllib.request.urlopen(url, timeout=120) as r, open(tmp / f"{repo}.{ext}", "wb") as f:
                    shutil.copyfileobj(r, f)
                with tarfile.open(tmp / f"{repo}.{ext}", "r:*") as t:
                    t.getmembers()
        (tmp / ".complete").write_text(date + "\n")
        if d.exists():
            shutil.rmtree(d)
        tmp.rename(d)
    finally:
        if tmp.exists():
            shutil.rmtree(tmp)
    return d


def read_channel(path):
    out = {}
    for line in Path(path).read_text().splitlines():
        line = line.strip()
        if not line:
            continue
        k, _, v = line.partition("=")
        out[k.strip()] = v.strip()
    for k in ("base", "source"):
        v = out.get(k, "")
        if v and not DATE_RE.match(v):
            raise Refused(f"{path}: {k}={v} is not YYYY/MM/DD")
    if not out.get("base"):
        raise Refused(f"{path}: no base date")
    if out.get("source") and out["source"] < out["base"]:
        raise Refused(f"{path}: source {out['source']} is older than base {out['base']}")
    return out


def read_overrides(path):
    out = {}
    p = Path(path)
    if not p.exists():
        return out
    for n, line in enumerate(p.read_text().splitlines(), 1):
        if not line.strip():
            continue
        cols = line.split("\t")
        b = cols[0].strip()
        if not NAME_RE.match(b):
            raise Refused(f"{path}:{n}: bad pkgbase {b!r}")
        out[b] = (cols[1].strip() if len(cols) > 1 else "", cols[2].strip() if len(cols) > 2 else "")
    return out


def write_overrides(path, ov):
    lines = [f"{b}\t{a}\t{r}" for b, (a, r) in sorted(ov.items())]
    tmp = Path(str(path) + ".tmp")
    tmp.write_text("".join(x + "\n" for x in lines))
    tmp.replace(path)


def read_globs(path):
    return [x.strip() for x in Path(path).read_text().splitlines() if x.strip()]


def load_tracker(spec):
    if not spec:
        return []
    if re.match(r"^https?://", spec):
        with urllib.request.urlopen(spec, timeout=60) as r:
            data = json.load(r)
    else:
        data = json.loads(Path(spec).read_text())
    if not isinstance(data, list) or not all(isinstance(x, dict) for x in data):
        raise ValueError("not a list of advisories")
    return data


def candidates(snap, src, globs, tracker):
    out = {}
    for b in sorted(src.bases):
        sv, tv = snap.base_version(b), src.base_version(b)
        if sv is None or vercmp(tv, sv) <= 0:
            continue
        names = set(src.bases[b]) | {b}
        for g in globs:
            if any(fnmatch.fnmatchcase(n, g) for n in names):
                out[b] = f"always-security ({g}) {sv} -> {tv}"
                break
    for avg in tracker:
        fixed = avg.get("fixed")
        names = avg.get("packages")
        if not isinstance(fixed, str) or not fixed or avg.get("status") == "Not affected":
            continue
        if not isinstance(names, list):
            continue
        for name in names:
            if not isinstance(name, str):
                continue
            p = src.pkgs.get(name) or (src.pkgs.get(src.bases[name][0]) if name in src.bases else None)
            if not p:
                continue
            b = p.base
            sv, tv = snap.base_version(b), src.base_version(b)
            if sv is None or b in out:
                continue
            if vercmp(sv, fixed) < 0 <= vercmp(tv, fixed):
                out[b] = f"tracker {avg.get('name')} fixed in {fixed}"
    return out


def tar_add(t, name, data=None):
    ti = tarfile.TarInfo(name)
    ti.mtime = 0
    ti.uid = ti.gid = 0
    ti.uname = ti.gname = "root"
    if data is None:
        ti.type = tarfile.DIRTYPE
        ti.mode = 0o755
        t.addfile(ti)
    else:
        ti.mode = 0o644
        ti.size = len(data)
        t.addfile(ti, io.BytesIO(data))


def write_repo(out, repo, ext, merged, sources):
    want = {p.entry: p for p in merged.values() if p.repo == repo}
    seen = set()
    path = Path(out) / f"{repo}.{ext}.tar.gz"
    with open(path, "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, compresslevel=9) as gz:
            with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as t:
                for origin, root in sources.items():
                    with tarfile.open(Path(root) / f"{repo}.{ext}", "r:*") as src:
                        for m in src:
                            if not m.isfile():
                                continue
                            entry, _, leaf = m.name.partition("/")
                            p = want.get(entry)
                            if p is None or p.origin != origin or leaf not in ("desc", "files") or (ext == "db" and leaf != "desc"):
                                continue
                            data = src.extractfile(m).read()
                            if leaf == "desc" and data != p.raw:
                                raise Refused(f"{repo}.{ext}: {entry} desc differs from {repo}.db")
                            if entry not in seen:
                                seen.add(entry)
                                tar_add(t, entry + "/")
                            tar_add(t, f"{entry}/{leaf}", data)
    missing = set(want) - seen
    if missing:
        raise Refused(f"{repo}.{ext}: no entries for {sorted(missing)[:5]}")
    shutil.copyfile(path, Path(out) / f"{repo}.{ext}")
    return len(seen)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_release(root):
    pkgs = {}
    for repo in REPOS:
        pkgs.update(read_db(Path(root) / f"{repo}.db", repo))
    return pkgs


def check_release(root, prev=None, allow_downgrade=()):
    root = Path(root)
    man = json.loads((root / "manifest.json").read_text())
    pkgs = read_release(root)
    problems = []
    for repo in REPOS:
        for ext in ("db", "files"):
            f = root / f"{repo}.{ext}"
            if sha256(f) != man["files"][f"{repo}.{ext}"]:
                problems.append(f"{f.name}: checksum does not match manifest")
    broken = broken_deps(pkgs) - {tuple(x) for x in man.get("broken_in_base", [])}
    for n, d in sorted(broken):
        problems.append(f"{n} needs {d}, which nothing provides")
    for n, p in pkgs.items():
        if not NAME_RE.match(n) or "/" in p.filename or not p.filename.startswith(p.entry + "-"):
            problems.append(f"{n}: unexpected filename {p.filename}")
        if not p.list("PGPSIG"):
            problems.append(f"{n}: no packager signature in the db entry")
    srcset = {n for n, v in man["packages"].items() if v.get("from") == "source"}
    for n in srcset:
        if n not in pkgs or pkgs[n].version != man["packages"][n]["version"]:
            problems.append(f"{n}: manifest says {man['packages'][n]['version']}, db has {pkgs[n].version if n in pkgs else 'nothing'}")
    if prev:
        old = read_release(prev)
        for n, p in old.items():
            q = pkgs.get(n)
            if q and vercmp(q.version, p.version) < 0 and q.base not in allow_downgrade:
                problems.append(f"{n} goes backwards: {p.version} -> {q.version}")
    return problems, man


def cmd_fetch(a):
    Path(a.cache).mkdir(parents=True, exist_ok=True)
    for d in a.dates:
        print(fetch(a.cache, d))


def load_pair(a, chan):
    files = not getattr(a, "no_files", False)
    snap = Snapshot(cache_dir(a.cache, chan["base"]), files)
    src = Snapshot(cache_dir(a.cache, chan["source"]), files) if chan.get("source") else None
    return snap, src


def cmd_propose(a):
    chan = read_channel(a.channel)
    if a.source:
        chan["source"] = a.source
    if not chan.get("source"):
        raise Refused("no source date, pass --source")
    a.no_files = True
    snap, src = load_pair(a, chan)
    try:
        tracker = load_tracker(a.tracker)
    except Exception as e:
        print(f"warning: security tracker {a.tracker} unavailable ({e}), using the always-security list only", file=sys.stderr)
        tracker = []
    found = candidates(snap, src, read_globs(a.always), tracker)
    ov = read_overrides(a.overrides)
    new = {b: r for b, r in found.items() if b not in ov}
    for b, r in sorted(found.items()):
        print(f"{'new' if b in new else 'have'}\t{b}\t{r}")
    if a.write:
        if new:
            today = time.strftime("%Y-%m-%d", time.gmtime())
            for b, r in new.items():
                ov[b] = (today, r.split(" ")[0])
            write_overrides(a.overrides, ov)
        if ov and a.source and a.source != read_channel(a.channel).get("source"):
            write_channel(a.channel, chan)
    if a.exit_code and new:
        sys.exit(3)


def write_channel(path, chan):
    tmp = Path(str(path) + ".tmp")
    tmp.write_text("".join(f"{k}={chan[k]}\n" for k in ("base", "source") if chan.get(k)))
    tmp.replace(path)


def plan(a):
    chan = read_channel(a.channel)
    ov = read_overrides(a.overrides)
    snap, src = load_pair(a, chan)
    log = []
    if not src or not ov:
        return chan, snap, src, {}, dict(snap.pkgs), log
    for p in snap.pkgs.values():
        p.origin = "base"
    chosen, merged = resolve(snap, src, list(ov), a.max_bases, log)
    return chan, snap, src, chosen, merged, log


def cmd_resolve(a):
    chan, snap, src, chosen, merged, log = plan(a)
    for line in log:
        print(line, file=sys.stderr)
    for b, why in sorted(chosen.items(), key=lambda x: (x[1] != "requested", x[0])):
        print(f"{b}\t{snap.base_version(b) or '-'}\t{src.base_version(b)}\t{why}")
    print(f"{len(chosen)} pkgbases, {sum(len(src.bases[b]) for b in chosen)} packages from {chan.get('source')} on top of {chan['base']}", file=sys.stderr)


def cmd_build(a):
    chan, snap, src, chosen, merged, log = plan(a)
    for line in log:
        print(line, file=sys.stderr)
    out = Path(a.out)
    if out.exists():
        raise Refused(f"{out} exists")
    tmp = Path(tempfile.mkdtemp(prefix=".build-", dir=out.parent))
    tmp.chmod(0o755)
    try:
        for p in merged.values():
            if p.origin is None:
                p.origin = "base"
        roots = {"base": snap.root}
        if src and chosen:
            roots["source"] = src.root
        counts = {}
        for repo in REPOS:
            for ext in ("db", "files"):
                counts[f"{repo}.{ext}"] = write_repo(tmp, repo, ext, merged, roots)
        keys_base = {issuer(p.list("PGPSIG")[0]) for p in snap.pkgs.values() if p.list("PGPSIG")}
        new_keys = sorted({issuer(p.list("PGPSIG")[0]) for p in merged.values() if p.origin == "source" and p.list("PGPSIG")} - keys_base - {None})
        man = {
            "base": chan["base"],
            "source": chan.get("source") if chosen else None,
            "built": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "overrides": {b: why for b, why in sorted(chosen.items())},
            "new_signing_keys": new_keys,
            "broken_in_base": sorted(broken_deps(snap.pkgs)),
            "packages": {n: {"version": p.version, "repo": p.repo, "from": p.origin} for n, p in sorted(merged.items()) if p.origin == "source"},
            "counts": counts,
            "files": {},
        }
        for repo in REPOS:
            for ext in ("db", "files"):
                man["files"][f"{repo}.{ext}"] = sha256(tmp / f"{repo}.{ext}")
        (tmp / "manifest.json").write_text(json.dumps(man, indent=1, sort_keys=True) + "\n")
        (tmp / "date").write_text(chan["base"] + "\n")
        problems, _ = check_release(tmp, a.prev, tuple(a.allow_downgrade or ()))
        if problems:
            raise Refused("release check failed:\n  " + "\n  ".join(problems[:40]))
        if a.sign_key:
            sign(tmp, a.sign_key)
        tmp.rename(out)
    finally:
        if tmp.exists():
            shutil.rmtree(tmp)
    if new_keys:
        print(f"warning: overlay packages signed by keys no base package used: {', '.join(new_keys)}", file=sys.stderr)
    print(f"{out}: {len(chosen)} pkgbases overlaid, {len(man['packages'])} packages from {man['source']} on {man['base']}")


def sign(root, key):
    for repo in REPOS:
        for ext in ("db", "files"):
            for name in (f"{repo}.{ext}", f"{repo}.{ext}.tar.gz"):
                f = Path(root) / name
                subprocess.run(["gpg", "--batch", "--yes", "--local-user", key, "--detach-sign", "--no-armor", "-o", f"{f}.sig", str(f)], check=True)


def cmd_check(a):
    problems, man = check_release(a.release, a.prev, tuple(a.allow_downgrade or ()))
    for p in problems:
        print(p)
    if problems:
        sys.exit(1)
    print(f"{a.release}: ok, base {man['base']}, {len(man['overrides'])} pkgbases from {man['source']}")


def cmd_same(a):
    files = [json.loads((Path(r) / "manifest.json").read_text())["files"] for r in (a.a, a.b)]
    sys.exit(0 if files[0] == files[1] else 1)


def cmd_prune(a):
    chan = read_channel(a.channel)
    if not DATE_RE.match(a.new_base):
        raise Refused("new base must be YYYY/MM/DD")
    if a.new_base < chan["base"]:
        raise Refused(f"{a.new_base} is older than the current base {chan['base']}")
    ov = read_overrides(a.overrides)
    nb = Snapshot(cache_dir(a.cache, a.new_base), False)
    src = Snapshot(cache_dir(a.cache, chan["source"]), False) if chan.get("source") else None
    keep = {}
    for b, v in ov.items():
        tv = src.base_version(b) if src else None
        nv = nb.base_version(b)
        if tv is not None and (nv is None or vercmp(nv, tv) < 0):
            keep[b] = v
            print(f"keep\t{b}\t{nv or '-'} < {tv}")
        else:
            print(f"drop\t{b}\t{nv or '-'} covers {tv or '-'}")
    chan["base"] = a.new_base
    if not keep or (chan.get("source") and chan["source"] <= a.new_base):
        if keep and chan.get("source"):
            raise Refused(f"source {chan['source']} is not newer than the new base but overrides remain: {sorted(keep)}")
        chan.pop("source", None)
        keep = {}
    write_overrides(a.overrides, keep)
    write_channel(a.channel, chan)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="stablectl")
    ap.add_argument("--cache", default=os.environ.get("STABLE_CACHE", str(Path.home() / ".cache/fiordland-stable")))
    ap.add_argument("--channel", default=str(HERE / "channel"))
    ap.add_argument("--overrides", default=str(HERE / "security-overrides"))
    ap.add_argument("--max-bases", type=int, default=250)
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("fetch")
    s.add_argument("dates", nargs="+")
    s.set_defaults(fn=cmd_fetch)
    s = sub.add_parser("propose")
    s.add_argument("--source")
    s.add_argument("--always", default=str(HERE / "always-security"))
    s.add_argument("--tracker", default="")
    s.add_argument("--write", action="store_true")
    s.add_argument("--exit-code", action="store_true")
    s.set_defaults(fn=cmd_propose)
    s = sub.add_parser("resolve")
    s.set_defaults(fn=cmd_resolve)
    s = sub.add_parser("build")
    s.add_argument("--out", required=True)
    s.add_argument("--prev")
    s.add_argument("--sign-key")
    s.add_argument("--allow-downgrade", action="append")
    s.set_defaults(fn=cmd_build)
    s = sub.add_parser("check")
    s.add_argument("release")
    s.add_argument("--prev")
    s.add_argument("--allow-downgrade", action="append")
    s.set_defaults(fn=cmd_check)
    s = sub.add_parser("same")
    s.add_argument("a")
    s.add_argument("b")
    s.set_defaults(fn=cmd_same)
    s = sub.add_parser("prune")
    s.add_argument("new_base")
    s.set_defaults(fn=cmd_prune)
    a = ap.parse_args(argv)
    try:
        a.fn(a)
    except Refused as e:
        print(f"refused: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
