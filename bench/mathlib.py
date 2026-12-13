"""Time a full Mathlib build in a fresh checkout, including Julia kernel verification."""
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import signal
import subprocess
import sys
import time

RESULTS = Path("results")
ROOT = Path("mathlib")
BUILD = ROOT / ".lake/build"
LIB = BUILD / "lib/lean"


def pss(pid):
    """Sum proportional resident memory including children without double-counting mmap."""
    total = 0
    todo = [pid]
    seen = set()
    while todo:
        child = todo.pop()
        if child in seen:
            continue
        seen.add(child)
        proc = Path("/proc") / str(child)
        try:
            for line in (proc / "smaps_rollup").read_text().splitlines():
                if line.startswith("Pss:"):
                    total += int(line.split()[1])
                    break
            for children in (proc / "task").glob("*/children"):
                todo.extend(map(int, children.read_text().split()))
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            continue
    return total


def modules():
    return sorted(str(p.relative_to(LIB)) for p in LIB.rglob("*.olean"))


def measure(cmd, leg):
    start = time.monotonic()
    peak = 0
    report = 0
    resume = False
    with open("build.log", "wb") as log:
        proc = subprocess.Popen(cmd, cwd=ROOT, stdout=log, stderr=log, start_new_session=True)
        while proc.poll() is None:
            elapsed = time.monotonic() - start
            peak = max(peak, pss(proc.pid))
            if elapsed >= report:
                print(f"{elapsed:.0f}s, {len(modules())} oleans, peak PSS {peak} KiB")
                report += 120
            if elapsed >= 300 * 60 and leg < 3:
                resume = True
                os.killpg(proc.pid, signal.SIGTERM)
                try:
                    proc.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid, signal.SIGKILL)
                    proc.wait()
                break
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
    elapsed = time.monotonic() - start
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return dict(seconds=elapsed, peak_pss_kib=peak, max_rss_kib=usage.ru_maxrss,
                cpu_seconds=usage.ru_utime + usage.ru_stime, resume=resume, exit=proc.returncode)


def run(mode, leg):
    RESULTS.mkdir(exist_ok=True)
    if leg == 1 and list(ROOT.glob("**/.lake/build/**/*.olean")):
        raise RuntimeError("nonempty build")
    cmd = ["lake", "build", "Mathlib"]
    if mode == "julia":
        cmd = ["julia", "--startup-file=no", "--threads=1", "--project=..", "-e",
               'using Lean; Lean.build("Mathlib"; check_only=true)']
    stats = measure(cmd, leg)
    paths = modules()
    names = "\n".join(paths)
    stats.update(mode=mode, leg=leg, modules=len(paths),
                 sha256=hashlib.sha256(names.encode()).hexdigest(),
                 bytes=sum(p.stat().st_size for p in BUILD.rglob("*") if p.is_file()),
                 c_files=len(list(BUILD.rglob("*.c"))))
    log = Path("build.log").read_text(errors="replace")
    match = re.search(r"Julia kernel checked (\d+) declaration roots in (\d+) groups", log)
    if match:
        stats.update(roots=int(match[1]), groups=int(match[2]))
    print(stats)
    base = RESULTS / f"{mode}-{leg}"
    base.with_suffix(".json").write_text(json.dumps(stats, indent=2))
    base.with_suffix(".modules").write_text(names)
    base.with_suffix(".log").write_text(log)
    if stats["resume"]:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("resume=yes", file=out)
        return
    if stats["exit"] != 0:
        print("\n".join([line for line in log.splitlines() if "error" in line.lower()][:30]))
        raise RuntimeError("build failed")
    expected = {"Mathlib.olean"}
    for line in (ROOT / "Mathlib.lean").read_text().splitlines():
        if m := re.search(r"\bimport (Mathlib\.\S+)", line):
            expected.add(m[1].replace(".", "/") + ".olean")
    if len(expected) != 8713 or not expected.issubset(paths):
        raise RuntimeError(f"expected {len(expected)} modules, missing {sorted(expected-set(paths))[:10]}")
    if mode == "julia" and (not match or stats["roots"] <= 0 or stats["groups"] <= 0):
        raise RuntimeError("missing Julia kernel verdict")


def compare():
    print("| Method | Build seconds | CPU seconds | Peak PSS MiB | Max RSS MiB | Bytes | C files | Modules |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    digests = set()
    times = []
    for mode in ("lake", "julia"):
        rows = [json.loads(p.read_text()) for p in sorted(RESULTS.glob(f"{mode}-*.json"))]
        last = rows[-1]
        if last["exit"] or last["resume"] or not all(r["resume"] for r in rows[:-1]):
            raise RuntimeError(f"{mode} did not finish")
        digests.add(last["sha256"])
        times.append(sum(r["seconds"] for r in rows))
        cpu = sum(r["cpu_seconds"] for r in rows)
        pss_peak = max(r["peak_pss_kib"] for r in rows) / 1024
        rss = max(r["max_rss_kib"] for r in rows) / 1024
        print(f"| {mode} | {times[-1]:.2f} | {cpu:.2f} | {pss_peak:.0f} | {rss:.0f} | "
              f"{last['bytes']} | {last['c_files']} | {last['modules']} |")
    if len(digests) != 1:
        raise RuntimeError("module lists differ")
    print(f"\nJulia / Lake wall time ratio {times[1]/times[0]:.3f}. "
          f"Julia verified {last['roots']} roots in {last['groups']} groups.")


if __name__ == "__main__":
    if sys.argv[1] == "compare":
        compare()
    else:
        run(sys.argv[1], int(sys.argv[2]))
