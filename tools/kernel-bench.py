#!/usr/bin/env python3
import argparse
import glob
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

ZSTD_URL = "https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz"
ZSTD_SHA256 = "eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3"


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw).stdout


def pkg_temp():
    best = None
    for zone in glob.glob("/sys/class/thermal/thermal_zone*"):
        try:
            kind = open(f"{zone}/type").read().strip()
            if kind == "x86_pkg_temp":
                return int(open(f"{zone}/temp").read()) / 1000
            if best is None:
                best = int(open(f"{zone}/temp").read()) / 1000
        except OSError:
            continue
    return best


def cooldown(limit, longest=120):
    start = time.time()
    while time.time() - start < longest:
        t = pkg_temp()
        if t is None or t <= limit:
            return
        time.sleep(3)


def perf_messaging():
    out = run(["perf", "bench", "sched", "messaging", "-g", "16", "-l", "2000"])
    return float(re.search(r"Total time:\s*([\d.]+)", out).group(1))


def perf_pipe():
    out = run(["perf", "bench", "sched", "pipe", "-l", "500000"])
    return float(re.search(r"([\d.]+)\s*usecs/op", out).group(1))


def perf_syscall():
    out = run(["perf", "bench", "syscall", "basic", "-l", "10000000"])
    return float(re.search(r"([\d,]+)\s*ops/sec", out).group(1).replace(",", ""))


def sysbench_threads():
    out = run(["sysbench", "threads", f"--threads={os.cpu_count() * 8}", "--time=10", "run"])
    return float(re.search(r"total number of events:\s*(\d+)", out).group(1)) / 10


def cyclictest_loaded():
    load = subprocess.Popen(["stress-ng", "--cpu", str(os.cpu_count()), "--io", "2", "--vm", "2",
                             "--vm-bytes", "256M", "--timeout", "40s", "--quiet"])
    try:
        time.sleep(3)
        out = run(["cyclictest", "-q", "-m", "-S", "-p", "90", "-i", "500", "-D", "30", "-h", "5000"])
    finally:
        load.wait()
    counts = {}
    for line in out.splitlines():
        if line.startswith("#") or not line.strip():
            continue
        parts = line.split()
        if not parts[0].isdigit():
            continue
        counts[int(parts[0])] = counts.get(int(parts[0]), 0) + sum(int(x) for x in parts[1:])
    total = sum(counts.values())
    seen, p99, p999 = 0, None, None
    for us in sorted(counts):
        seen += counts[us]
        if p99 is None and seen >= total * 0.99:
            p99 = us
        if p999 is None and seen >= total * 0.999:
            p999 = us
    mx = max(int(m) for m in re.findall(r"# Max Latencies:\s*(.*)", out)[0].split())
    return {"p99_us": p99, "p999_us": p999, "max_us": mx}


def zstd_source(cache):
    os.makedirs(cache, exist_ok=True)
    tarball = os.path.join(cache, "zstd-1.5.7.tar.gz")
    if not os.path.exists(tarball):
        urllib.request.urlretrieve(ZSTD_URL, tarball + ".part")
        os.rename(tarball + ".part", tarball)
    got = run(["sha256sum", tarball]).split()[0]
    if got != ZSTD_SHA256:
        sys.exit(f"zstd tarball checksum mismatch: {got}")
    return tarball


def compile_zstd(tarball):
    with tempfile.TemporaryDirectory(dir="/var/tmp") as work:
        with tarfile.open(tarball) as tf:
            tf.extractall(work, filter="data")
        src = os.path.join(work, "zstd-1.5.7")
        env = dict(os.environ, CC="gcc", CFLAGS="-O2")
        start = time.monotonic()
        subprocess.run(["make", "-C", src, f"-j{os.cpu_count()}", "lib-release", "zstd-release"],
                       check=True, capture_output=True, env=env)
        return time.monotonic() - start


def kernel_config():
    try:
        return subprocess.run(["zcat", "/proc/config.gz"], check=True, capture_output=True, text=True).stdout
    except (OSError, subprocess.CalledProcessError):
        path = f"/usr/lib/modules/{platform.release()}/build/.config"
        return open(path).read() if os.path.exists(path) else ""


def label():
    config = kernel_config()
    compiler = "clang" if "CONFIG_CC_IS_CLANG=y" in config else "gcc"
    lto = "thinlto" if "CONFIG_LTO_CLANG_THIN=y" in config else "fulllto" if "CONFIG_LTO_CLANG_FULL=y" in config else ""
    return "-".join(x for x in [platform.release(), compiler, lto] if x)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--out", default="/var/lib/kernel-bench")
    ap.add_argument("--cool", type=float, default=60)
    args = ap.parse_args()
    if os.geteuid() != 0:
        sys.exit("run as root, cyclictest needs realtime priority")
    for tool in ("perf", "cyclictest", "stress-ng", "sysbench", "make", "gcc"):
        if not shutil.which(tool):
            sys.exit(f"missing {tool}")
    tarball = zstd_source(os.path.join(args.out, "cache"))
    tests = {
        "sched_messaging_s": (perf_messaging, "lower"),
        "sched_pipe_us_per_op": (perf_pipe, "lower"),
        "syscall_ops_per_s": (perf_syscall, "higher"),
        "threads_events_per_s": (sysbench_threads, "higher"),
        "compile_zstd_s": (lambda: compile_zstd(tarball), "lower"),
    }
    results = {name: [] for name in tests}
    lat = []
    for r in range(args.rounds):
        for name, (fn, _) in tests.items():
            cooldown(args.cool)
            results[name].append(fn())
            print(f"round {r + 1} {name} {results[name][-1]:.4g}", flush=True)
        cooldown(args.cool)
        lat.append(cyclictest_loaded())
        print(f"round {r + 1} latency {lat[-1]}", flush=True)
    ac = None
    for p in glob.glob("/sys/class/power_supply/A*/online"):
        ac = open(p).read().strip() == "1"
    report = {
        "label": label(),
        "kernel": platform.release(),
        "proc_version": open("/proc/version").read().strip(),
        "cmdline": open("/proc/cmdline").read().strip(),
        "cpu": next(l.split(":", 1)[1].strip() for l in open("/proc/cpuinfo") if l.startswith("model name")),
        "on_ac": ac,
        "time": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "rounds": args.rounds,
        "tests": {name: {"better": tests[name][1], "median": statistics.median(v), "runs": v}
                  for name, v in results.items()},
        "latency_under_load": {k: statistics.median(x[k] for x in lat) for k in lat[0]},
        "latency_runs": lat,
    }
    os.makedirs(args.out, exist_ok=True)
    path = os.path.join(args.out, report["label"] + ".json")
    with open(path, "w") as f:
        json.dump(report, f, indent=1)
    print(path)


if __name__ == "__main__":
    main()
