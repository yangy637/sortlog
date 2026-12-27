#!/usr/bin/env python3
"""Generate deterministic sorting-scan logs and time the sortlog CLI.

Usage: python3 bench/gen_and_bench.py [--sizes 10000,100000,1000000] [--runs 3]
Log shape: 4 scanners round-robin, timestamps spread over 60 one-minute
windows, ~3% failures (E01/E03 alternating), unique barcodes. The CLI is
invoked as `moon run cmd/main -- <file>` from the repo root; the first
invocation (build) is a warm-up and is not timed.
"""
import argparse, os, subprocess, sys, tempfile, time

def gen(path, n):
    with open(path, "w") as f:
        for i in range(n):
            ts = (i * 3600) // max(n, 1)
            dev = f"SCAN-0{i % 4 + 1}"
            if i % 33 == 0:
                code = "E03" if (i // 33) % 2 else "E01"
                f.write(f"@{ts} {dev} ERR {code} PKG-{i}\n")
            else:
                f.write(f"@{ts} {dev} OK PKG-{i}\n")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sizes", default="10000,100000,1000000")
    ap.add_argument("--runs", type=int, default=3)
    args = ap.parse_args()
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = dict(os.environ, PATH=os.path.expanduser("~/.moon/bin") + ":" + os.environ["PATH"])
    with tempfile.TemporaryDirectory() as td:
        warm = os.path.join(td, "warm.log"); gen(warm, 100)
        subprocess.run(["moon", "run", "cmd/main", "--", warm], cwd=root, env=env,
                       capture_output=True, check=True)
        print(f"{'lines':>9} {'best_s':>8} {'median_s':>9} {'lines/s':>10} {'file_MB':>8}")
        for n in [int(x) for x in args.sizes.split(",")]:
            path = os.path.join(td, f"bench_{n}.log"); gen(path, n)
            size_mb = os.path.getsize(path) / 1e6
            times = []
            for _ in range(args.runs):
                t0 = time.perf_counter()
                r = subprocess.run(["moon", "run", "cmd/main", "--", path], cwd=root,
                                   env=env, capture_output=True, text=True)
                times.append(time.perf_counter() - t0)
                assert r.returncode == 0, r.stderr[-500:]
                assert f"总计: {n}" in r.stdout, r.stdout[:200]
            times.sort()
            best, med = times[0], times[len(times)//2]
            print(f"{n:>9} {best:>8.3f} {med:>9.3f} {n/med:>10.0f} {size_mb:>8.1f}")

if __name__ == "__main__":
    main()
