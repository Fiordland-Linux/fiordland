#!/usr/bin/env python3
import argparse
import ctypes
import hashlib
import json
import os
import random
import re
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
LIBC = ctypes.CDLL(None, use_errno=True)
PYPERF = ["chaos", "deltablue", "fannkuch", "float", "go", "hexiom", "json_dumps", "json_loads", "nbody",
          "nqueens", "raytrace", "regex_v8", "richards", "spectral_norm", "deepcopy", "xml_etree",
          "generators", "unpack_sequence"]


def sh(cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def prepare(work, corpus, tools):
    os.makedirs(work, exist_ok=True)
    p = lambda n: os.path.join(work, n)
    if not os.path.exists(p("silesia.tar")):
        shutil.copy(corpus, p("silesia.tar"))
    if not os.path.exists(p("samba")):
        shutil.copy(os.path.join(os.path.dirname(corpus), "silesia", "samba"), p("samba"))
    if not os.path.exists(p("silesia.tar.zst")):
        sh(["zstd", "-q", "-3", "-T1", "-f", p("silesia.tar"), "-o", p("silesia.tar.zst")])
    if not os.path.exists(p("silesia.tar.xz")):
        sh(["xz", "-k", "-6", "-T1", "-c", p("silesia.tar")], stdout=open(p("silesia.tar.xz"), "wb"))
    if not os.path.exists(p("audio.wav")):
        sh(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i",
            "anoisesrc=d=120:c=pink:r=48000:a=0.3:seed=1", "-f", "lavfi", "-i",
            "sine=f=220:d=120:r=48000,volume=0.4", "-filter_complex", "[0][1]amix=inputs=2,aformat=channel_layouts=stereo",
            "-c:a", "pcm_s16le", p("audio.wav")])
    if not os.path.exists(p("audio.flac")):
        sh(["flac", "-s", "-5", "-f", "-o", p("audio.flac"), p("audio.wav")])
    if not os.path.exists(p("video.ivf")):
        sh(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30:d=10,noise=alls=12:allf=t",
            "-c:v", "libsvtav1", "-preset", "8", "-crf", "35", "-pix_fmt", "yuv420p", p("video.ivf")])
    if not os.path.exists(p("image.ppm")):
        sh(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "mandelbrot=s=3840x2160:end_pts=1,noise=alls=8",
            "-frames:v", "1", p("image.ppm")])
    if not os.path.exists(p("image.jpg")):
        sh(["cjpeg", "-quality", "90", "-outfile", p("image.jpg"), p("image.ppm")])
    if tools.get("cwebp") and not os.path.exists(p("image.webp")):
        sh([tools["cwebp"], "-quiet", "-q", "80", p("image.ppm"), "-o", p("image.webp")])
    return {n: sha(p(n)) for n in sorted(os.listdir(work)) if os.path.isfile(p(n))}


def cases(work, tools, codec):
    w = lambda n: os.path.join(work, n)
    py = sys.executable
    c = [
        ("zstd", "zstd -3 compress silesia.tar", ["zstd", "-q", "-3", "-T1", "-c", w("silesia.tar")], ["libzstd.so.1"]),
        ("zstd", "zstd -19 compress samba", ["zstd", "-q", "-19", "-T1", "-c", w("samba")], ["libzstd.so.1"]),
        ("zstd", "zstd decompress silesia.tar.zst", ["zstd", "-q", "-d", "-c", w("silesia.tar.zst")], ["libzstd.so.1"]),
        ("xz", "xz -6 compress samba", ["xz", "-6", "-T1", "-c", w("samba")], ["liblzma.so.5"]),
        ("xz", "xz decompress silesia.tar.xz", ["xz", "-d", "-T1", "-c", w("silesia.tar.xz")], ["liblzma.so.5"]),
        ("lz4", "lz4 compress silesia.tar x5", [codec, "lz4", w("silesia.tar"), "5"], ["liblz4.so.1"]),
        ("lz4", "lz4 decompress silesia.tar x10", [codec, "lz4d", w("silesia.tar"), "10"], ["liblz4.so.1"]),
        ("zlib-ng", "zlib-ng -6 compress samba x3", [codec, "zng", w("samba"), "3"], ["libz-ng.so.2"]),
        ("zlib-ng", "zlib-ng decompress samba x20", [codec, "zngd", w("samba"), "20"], ["libz-ng.so.2"]),
        ("dav1d", "dav1d decode 1080p AV1, 1 thread", ["dav1d", "-q", "--threads", "1", "-i", w("video.ivf"), "-o", "/dev/null", "--muxer", "null"], ["libdav1d.so.7"]),
        ("flac", "flac -8 encode 120 s stereo", ["flac", "-s", "-8", "-c", w("audio.wav")], ["libFLAC.so.14"]),
        ("flac", "flac decode 120 s stereo", ["flac", "-s", "-d", "-c", w("audio.flac")], ["libFLAC.so.14"]),
        ("opus", "opus encode 120 s 128k (ffmpeg)", ["ffmpeg", "-v", "error", "-threads", "1", "-i", w("audio.wav"), "-c:a", "libopus", "-b:a", "128k", "-f", "null", "-"], ["libopus.so.0"]),
        ("sqlite", "sqlite in-memory workload (python)", [py, os.path.join(HERE, "sqlite_load.py")], ["libsqlite3.so.0"]),
        ("libjpeg-turbo", "djpeg 3840x2160 x1", ["djpeg", "-outfile", "/dev/null", w("image.jpg")], ["libjpeg.so.8"]),
        ("libjpeg-turbo", "cjpeg q90 3840x2160", ["cjpeg", "-quality", "90", "-outfile", "/dev/null", w("image.ppm")], ["libjpeg.so.8"]),
    ]
    if tools.get("cwebp"):
        c.append(("libwebp", "cwebp q80 3840x2160", [tools["cwebp"], "-quiet", "-q", "80", w("image.ppm"), "-o", "/dev/null"], ["libwebp.so.7"]))
        c.append(("libwebp", "dwebp 3840x2160", [tools["dwebp"], "-quiet", w("image.webp"), "-ppm", "-o", "/dev/null"], ["libwebp.so.7"]))
    return c


OPENSSL = [
    ("aes-256-gcm 16 KiB", ["-evp", "aes-256-gcm"]),
    ("chacha20-poly1305 16 KiB", ["-evp", "chacha20-poly1305"]),
    ("sha256 16 KiB", ["-evp", "sha256"]),
    ("sha512 16 KiB", ["-evp", "sha512"]),
    ("rsa2048 sign", ["rsa2048"]),
    ("ecdsa p256 sign", ["ecdsap256"]),
]


def resolves(argv, sonames, libdir, env):
    exe = shutil.which(argv[0]) or argv[0]
    out = subprocess.run(["ldd", exe], capture_output=True, text=True, env=env).stdout
    if argv[0] == sys.executable and "libsqlite3.so.0" in sonames:
        mod = subprocess.run([sys.executable, "-c", "import _sqlite3; print(_sqlite3.__file__)"],
                             capture_output=True, text=True, env=env).stdout.strip()
        out = subprocess.run(["ldd", mod], capture_output=True, text=True, env=env).stdout
    for so in sonames:
        m = re.search(rf"{re.escape(so)} => (\S+)", out)
        if not m or not m.group(1).startswith(libdir.rstrip("/") + "/"):
            return False
    return True


PERF_ATTR = "IIQQQQQIIQ"


def perf_open(pid, config):
    flags = (1 << 0) | (1 << 1) | (1 << 5) | (1 << 6) | (1 << 12)
    buf = ctypes.create_string_buffer(struct.pack(PERF_ATTR, 0, 64, config, 0, 0, 0, flags, 0, 0, 0), 64)
    fd = LIBC.syscall(298, buf, pid, -1, -1, 0)
    if fd < 0:
        e = ctypes.get_errno()
        raise OSError(e, f"perf_event_open: {os.strerror(e)}")
    return fd


def counted(argv, env, cpu, capture=False):
    exe = shutil.which(argv[0], path=env.get("PATH")) or argv[0]
    out = tempfile.TemporaryFile()
    err = tempfile.TemporaryFile()
    r, w = os.pipe()
    t0 = time.perf_counter()
    pid = os.fork()
    if pid == 0:
        try:
            os.close(w)
            os.read(r, 1)
            os.sched_setaffinity(0, {cpu})
            os.dup2(out.fileno() if capture else os.open(os.devnull, os.O_WRONLY), 1)
            os.dup2(err.fileno(), 2)
            os.execve(exe, argv, env)
        finally:
            os._exit(127)
    os.close(r)
    fds = [perf_open(pid, 0), perf_open(pid, 1)]
    os.write(w, b"x")
    os.close(w)
    _, status, ru = os.wait4(pid, 0)
    wall = time.perf_counter() - t0
    cycles, instructions = (struct.unpack("Q", os.read(fd, 8))[0] for fd in fds)
    for fd in fds:
        os.close(fd)
    code = os.waitstatus_to_exitcode(status)
    err.seek(0)
    if code != 0:
        raise RuntimeError(f"{argv[0]} failed ({code}): {err.read().decode(errors='replace')[-400:]}")
    out.seek(0)
    return {"cycles": cycles, "instructions": instructions, "cpu": ru.ru_utime + ru.ru_stime, "wall": wall,
            "stdout": out.read().decode(errors="replace") if capture else ""}


def openssl_rate(args, env, cpu, seconds):
    m = counted(["openssl", "speed", "-mr", "-seconds", str(seconds), "-bytes", "16384", *args], env, cpu, capture=True)
    runs = re.findall(r"^\+R(\d*):(\d+):", m["stdout"], re.M)
    if runs:
        return int(runs[0][1]) / (m["cycles"] / len(runs) / 1e9)
    rate = re.search(r"^\+F:\d+:[^:]+:([\d.]+)", m["stdout"], re.M)
    if rate:
        return float(rate.group(1)) / 16384 * seconds / (m["cycles"] / 1e9)
    rate = re.search(r"^\+F\d+:\d+:\d+:([\d.]+)", m["stdout"], re.M)
    if rate:
        return float(rate.group(1)) * seconds / (m["cycles"] / 1e9)
    raise RuntimeError(m["stdout"][-400:])


def env_for(libdir):
    e = dict(os.environ)
    e["LD_LIBRARY_PATH"] = libdir
    e.pop("PYTHONPATH", None)
    return e


def summarize(samples):
    s = sorted(samples)
    q = statistics.quantiles(s, n=4) if len(s) >= 4 else [s[0], statistics.median(s), s[-1]]
    return {"median": statistics.median(s), "min": s[0], "max": s[-1], "q1": q[0], "q3": q[2], "n": len(s)}


def record(pkg, metric, lower, samples):
    return {"package": pkg, "metric": metric, "lower_is_better": lower,
            "levels": {lv: summarize([x["cycles"] for x in v]) for lv, v in samples.items()},
            "instructions": {lv: statistics.median(x["instructions"] for x in v) for lv, v in samples.items()},
            "cpu_seconds": {lv: summarize([x["cpu"] for x in v]) for lv, v in samples.items()},
            "wall_seconds": {lv: statistics.median(x["wall"] for x in v) for lv, v in samples.items()}}


def run_cases(levels, work, tools, codec, rounds, cpu, only):
    results = {}
    todo = [c for c in cases(work, tools, codec) if not only or c[0] in only]
    for pkg, name, argv, sonames in todo:
        ok = {lv: resolves(argv, sonames, d, env_for(d)) for lv, d in levels.items()}
        if not all(ok.values()):
            print(f"skip {name}: libraries do not resolve into the level dirs {ok}", file=sys.stderr)
            continue
        samples = {lv: [] for lv in levels}
        counted(argv, env_for(levels["generic"]), cpu)
        for r in range(rounds):
            order = list(levels)
            random.shuffle(order)
            for lv in order:
                samples[lv].append(counted(argv, env_for(levels[lv]), cpu))
        results[name] = record(pkg, "user-space cycles", True, samples)
        print(fmt_row(name, results[name]), flush=True)
    return results


def run_openssl(levels, rounds, cpu, seconds):
    results = {}
    for name, args in OPENSSL:
        if not all(resolves(["openssl"], ["libcrypto.so.4"], d, env_for(d)) for d in levels.values()):
            print("skip openssl: libcrypto does not resolve into the level dirs", file=sys.stderr)
            return results
        samples = {lv: [] for lv in levels}
        for r in range(rounds):
            order = list(levels)
            random.shuffle(order)
            for lv in order:
                samples[lv].append(openssl_rate(args, env_for(levels[lv]), cpu, seconds))
        name = "openssl " + name
        results[name] = {"package": "openssl", "metric": "operations per billion user-space cycles", "lower_is_better": False,
                         "levels": {lv: summarize(v) for lv, v in samples.items()}}
        print(fmt_row(name, results[name]), flush=True)
    return results


def run_pyperf(levels, venv_python, cpu, out_dir, benches, rounds):
    import pyperf
    bmdir = subprocess.run([venv_python, "-c", "import pyperformance, os; print(os.path.join(os.path.dirname(pyperformance.__file__), 'data-files', 'benchmarks'))"],
                           capture_output=True, text=True, check=True).stdout.strip()
    results = {}
    tmp = os.path.join(out_dir, "py-calibrate.json")
    for bm in benches:
        script = os.path.join(bmdir, f"bm_{bm}", "run_benchmark.py")
        if not os.path.exists(script):
            continue
        if not all(resolves([venv_python], ["libpython3.14.so.1.0"], d, env_for(d)) for d in levels.values()):
            print(f"skip pyperf {bm}: libpython does not resolve into the level dirs", file=sys.stderr)
            continue
        base = [venv_python, script, "--worker", "--worker-task", "0", "--values", "1", "--warmups", "1"]
        if os.path.exists(tmp):
            os.unlink(tmp)
        counted(base + ["--loops", "1", "-o", tmp], env_for(levels["generic"]), cpu)
        per_loop = pyperf.Benchmark.load(tmp).get_values()[0]
        loops = max(1, round(0.5 / max(per_loop, 1e-6)))
        argv = base + ["--loops", str(loops), "-o", tmp]
        samples = {lv: [] for lv in levels}
        for r in range(rounds):
            order = list(levels)
            random.shuffle(order)
            for lv in order:
                if os.path.exists(tmp):
                    os.unlink(tmp)
                samples[lv].append(counted(argv, env_for(levels[lv]), cpu))
        name = f"python {bm}"
        results[name] = record("python", f"user-space cycles, {loops} loops", True, samples)
        print(fmt_row(name, results[name]), flush=True)
    return results


def fmt_row(name, r):
    g = r["levels"]["generic"]["median"]
    parts = []
    for lv, st in r["levels"].items():
        if lv == "generic":
            continue
        ratio = (g / st["median"]) if r["lower_is_better"] else (st["median"] / g)
        parts.append(f"{lv} {100 * (ratio - 1):+.1f}%")
    return f"{name}: " + ", ".join(parts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--level", action="append", required=True, help="NAME=LIBDIR, one must be generic")
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--codec", required=True)
    ap.add_argument("--cwebp")
    ap.add_argument("--dwebp")
    ap.add_argument("--rounds", type=int, default=9)
    ap.add_argument("--cpu", type=int, default=2)
    ap.add_argument("--openssl-seconds", type=int, default=2)
    ap.add_argument("--only", default="")
    ap.add_argument("--pyperf-python")
    ap.add_argument("--pyperf", default=",".join(PYPERF))
    ap.add_argument("-o", "--out", required=True)
    a = ap.parse_args()
    levels = dict(x.split("=", 1) for x in a.level)
    assert "generic" in levels
    only = set(filter(None, a.only.split(",")))
    tools = {"cwebp": a.cwebp, "dwebp": a.dwebp}
    inputs = prepare(a.work, a.corpus, tools)
    res = {"started": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "cpu": a.cpu, "rounds": a.rounds, "inputs": inputs,
           "levels": levels, "results": {}}
    if os.path.exists(a.out):
        with open(a.out) as f:
            old = json.load(f)
        res["results"] = old.get("results", {})
    res["results"].update(run_cases(levels, a.work, tools, a.codec, a.rounds, a.cpu, only))
    if not only or "openssl" in only:
        res["results"].update(run_openssl(levels, a.rounds, a.cpu, a.openssl_seconds))
    if a.pyperf_python and (not only or "python" in only):
        res["results"].update(run_pyperf(levels, a.pyperf_python, a.cpu, a.work, a.pyperf.split(","), a.rounds))
    res["finished"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    with open(a.out, "w") as f:
        json.dump(res, f, indent=1)


if __name__ == "__main__":
    main()
