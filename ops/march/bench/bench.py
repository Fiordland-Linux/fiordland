#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
import random
import re
import shutil
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PYPERF = ["chaos", "deltablue", "fannkuch", "float", "go", "hexiom", "json_dumps", "json_loads", "nbody",
          "nqueens", "pickle", "raytrace", "regex_v8", "richards", "spectral_norm", "deepcopy", "xml_etree",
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


def timed(argv, env, cpu):
    t0 = time.perf_counter()
    p = subprocess.Popen(["taskset", "-c", str(cpu), *argv], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
    _, status, ru = os.wait4(p.pid, 0)
    wall = time.perf_counter() - t0
    p.returncode = os.waitstatus_to_exitcode(status)
    err = p.stderr.read().decode(errors="replace")
    if p.returncode != 0:
        raise RuntimeError(f"{argv[0]} failed: {err[-400:]}")
    return ru.ru_utime + ru.ru_stime, wall


def openssl_rate(args, env, cpu, seconds):
    out = subprocess.run(["taskset", "-c", str(cpu), "openssl", "speed", "-elapsed", "-seconds", str(seconds),
                          "-bytes", "16384", *args], capture_output=True, text=True, env=env, check=True).stdout
    lines = [l for l in out.splitlines() if l.strip()]
    if args[0] == "-evp":
        v = lines[-1].split()[-1]
        return float(v.rstrip("k")) * 1000
    for l in lines:
        if re.match(r"^\s*(rsa\s+2048|256 bits ecdsa)", l):
            nums = re.findall(r"[0-9]+\.[0-9]+", l)
            return float(nums[2])
    raise RuntimeError(out[-400:])


def env_for(libdir):
    e = dict(os.environ)
    e["LD_LIBRARY_PATH"] = libdir
    e.pop("PYTHONPATH", None)
    return e


def summarize(samples):
    s = sorted(samples)
    q = statistics.quantiles(s, n=4) if len(s) >= 4 else [s[0], statistics.median(s), s[-1]]
    return {"median": statistics.median(s), "min": s[0], "max": s[-1], "q1": q[0], "q3": q[2], "n": len(s)}


def run_cases(levels, work, tools, codec, rounds, cpu, only):
    results = {}
    todo = [c for c in cases(work, tools, codec) if not only or c[0] in only]
    for pkg, name, argv, sonames in todo:
        ok = {lv: resolves(argv, sonames, d, env_for(d)) for lv, d in levels.items()}
        if not all(ok.values()):
            print(f"skip {name}: libraries do not resolve into the level dirs {ok}", file=sys.stderr)
            continue
        samples = {lv: [] for lv in levels}
        timed(argv, env_for(levels["generic"]), cpu)
        for r in range(rounds):
            order = list(levels)
            random.shuffle(order)
            for lv in order:
                samples[lv].append(timed(argv, env_for(levels[lv]), cpu)[0])
        results[name] = {"package": pkg, "metric": "cpu seconds", "lower_is_better": True,
                         "levels": {lv: summarize(v) for lv, v in samples.items()}}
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
        results[name] = {"package": "openssl", "metric": "ops or bytes per second", "lower_is_better": False,
                         "levels": {lv: summarize(v) for lv, v in samples.items()}}
        print(fmt_row(name, results[name]), flush=True)
    return results


def run_pyperf(levels, venv_python, cpu, out_dir, benches):
    import pyperf
    bmdir = subprocess.run([venv_python, "-c", "import pyperformance, os; print(os.path.join(os.path.dirname(pyperformance.__file__), 'data-files', 'benchmarks'))"],
                           capture_output=True, text=True, check=True).stdout.strip()
    results = {}
    for bm in benches:
        script = os.path.join(bmdir, f"bm_{bm}", "run_benchmark.py")
        if not os.path.exists(script):
            continue
        samples = {}
        order = list(levels)
        random.shuffle(order)
        for lv in order:
            env = env_for(levels[lv])
            if not resolves([venv_python], ["libpython3.14.so.1.0"], levels[lv], env):
                print(f"skip pyperf {bm}: libpython does not resolve into {levels[lv]}", file=sys.stderr)
                samples = None
                break
            out = os.path.join(out_dir, f"py-{bm}-{lv}.json")
            if os.path.exists(out):
                os.unlink(out)
            subprocess.run([venv_python, script, "--quiet", "--processes", "12", "--affinity", str(cpu),
                            "--inherit-environ", "LD_LIBRARY_PATH", "-o", out], env=env, check=True,
                           stdout=subprocess.DEVNULL)
            b = pyperf.BenchmarkSuite.load(out).get_benchmarks()
            vals = [v for x in b for v in x.get_values()]
            samples[lv] = vals
        if samples is None:
            continue
        name = f"python {bm}"
        results[name] = {"package": "python", "metric": "seconds per loop", "lower_is_better": True,
                         "levels": {lv: summarize(v) for lv, v in samples.items()}}
        print(fmt_row(name, results[name]), flush=True)
    return results


def fmt_row(name, r):
    g = r["levels"]["generic"]["median"]
    parts = []
    for lv, s in r["levels"].items():
        if lv == "generic":
            continue
        ratio = (g / s["median"]) if r["lower_is_better"] else (s["median"] / g)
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
        res["results"].update(run_pyperf(levels, a.pyperf_python, a.cpu, a.work, a.pyperf.split(",")))
    res["finished"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    with open(a.out, "w") as f:
        json.dump(res, f, indent=1)


if __name__ == "__main__":
    main()
