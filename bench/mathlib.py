"""Time a full Mathlib build in a fresh checkout, including Julia kernel verification."""
import hashlib
import json
from pathlib import Path
import re
import resource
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


def measure(cmd):
    start = time.monotonic()
    peak = 0
    report = 0
    start_utc = time.time()
    before_root = 0
    with open("build.log", "wb") as log:
        proc = subprocess.Popen(cmd, cwd=ROOT, stdout=log, stderr=log, start_new_session=True)
        while proc.poll() is None:
            elapsed = time.monotonic() - start
            peak = max(peak, pss(proc.pid))
            if not (LIB / "Mathlib.olean").exists():
                before_root = peak
            if elapsed >= report:
                print(f"{elapsed:.0f}s, {len(modules())} oleans, peak PSS {peak} KiB")
                report += 120
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
    elapsed = time.monotonic() - start
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    root = LIB / "Mathlib.olean"
    root_time = root.stat().st_mtime - start_utc if root.is_file() else None
    return dict(seconds=elapsed, peak_pss_kib=peak, max_rss_kib=usage.ru_maxrss,
                root_olean_seconds=root_time, peak_before_root_kib=before_root,
                cpu_seconds=usage.ru_utime + usage.ru_stime, exit=proc.returncode)


def run(mode):
    if mode not in ("lake", "julia"):
        raise ValueError(mode)
    RESULTS.mkdir(exist_ok=True)
    if list(ROOT.glob("**/.lake/build/**/*.olean")):
        raise RuntimeError("nonempty build")
    cmd = ["lake", "build", "Mathlib"]
    if mode == "julia":
        cmd = ["julia", "--startup-file=no", "--threads=1", "--project=..", "-e",
               'using Lean; Lean.build("Mathlib"; check_only=true)']
    stats = measure(cmd)
    paths = modules()
    names = "\n".join(paths)
    stats.update(mode=mode, modules=len(paths),
                 sha256=hashlib.sha256(names.encode()).hexdigest(),
                 bytes=sum(p.stat().st_size for p in BUILD.rglob("*") if p.is_file()),
                 c_files=len(list(BUILD.rglob("*.c"))))
    log = Path("build.log").read_text(errors="replace")
    match = re.search(r"Julia kernel checked (\d+) declaration roots in (\d+) groups", log)
    if match:
        stats.update(roots=int(match[1]), groups=int(match[2]))
    print(stats)
    print('\n'.join(log.splitlines()[:8]))
    base = RESULTS / mode
    base.with_suffix(".json").write_text(json.dumps(stats, indent=2))
    base.with_suffix(".modules").write_text(names)
    base.with_suffix(".log").write_text(log)
    if stats["exit"] != 0:
        print("\n".join([line for line in log.splitlines() if "error" in line.lower()][:30]))
        raise RuntimeError("build failed")
    expected = {"Mathlib.olean"}
    for line in (ROOT / "Mathlib.lean").read_text().splitlines():
        if m := re.search(r"\bimport (Mathlib\.\S+)", line):
            expected.add(m[1].replace(".", "/") + ".olean")
    if len(expected) != 8713 or not expected.issubset(paths):
        raise RuntimeError(f"expected {len(expected)} modules, missing {sorted(expected-set(paths))[:10]}")
    if mode == "julia" and (not match or stats["roots"] != 591542 or stats["groups"] != 620254):
        raise RuntimeError("missing or changed Julia kernel verdict")


def compare():
    print("| Method | Build seconds | CPU seconds | Peak PSS MiB | Max RSS MiB | Bytes | C files | Modules |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    records = {}
    for mode in ("lake", "julia"):
        row = json.loads((RESULTS / f"{mode}.json").read_text())
        if row["exit"]:
            raise RuntimeError(f"{mode} did not finish")
        records[mode] = row
        print(f"| {mode} | {row['seconds']:.2f} | {row['cpu_seconds']:.2f} | "
              f"{row['peak_pss_kib']/1024:.0f} | {row['max_rss_kib']/1024:.0f} | "
              f"{row['bytes']} | {row['c_files']} | {row['modules']} |")
    lake, julia = records["lake"], records["julia"]
    if lake["sha256"] != julia["sha256"]:
        raise RuntimeError("module lists differ")
    print(f"\nJulia / Lake wall time ratio {julia['seconds']/lake['seconds']:.3f}. "
          f"Julia verified {julia['roots']} roots in {julia['groups']} groups.")


if __name__ == "__main__":
    if sys.argv[1] == "compare":
        compare()
    else:
        run(sys.argv[1])
