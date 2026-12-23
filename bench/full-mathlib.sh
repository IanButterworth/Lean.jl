#!/usr/bin/env bash
# Run from the PR checkout after precompilation. Count userspace from exec,
# including each checker's startup, JIT, import and verification.
set -euo pipefail
export LC_ALL=C
cpu=$(awk '/Cpus_allowed_list/ {print $2}' /proc/self/status | cut -d, -f1 | cut -d- -f1)
root=$GITHUB_WORKSPACE
input=$root/Mathlib.ndjson
mkdir -p results
lscpu > results/cpu.txt
echo "CPU $cpu, input SHA-256 $EXPORT_SHA"
printf 'checker\trevision\tinstructions\twall_s\tuser_s\tsystem_s\tpeak_KiB\n' > results/counts.tsv

# Sample the runner outside perf. Keep progress in the job log even when
# the measured process exits before a result row is available.
monitor_memory() {
    local pid rss
    while sleep 1; do
        if [[ -s results/checker.pid ]]; then
            read -r pid < results/checker.pid || continue
            [[ $pid =~ ^[1-9][0-9]+$ ]] || continue
            grep -Fzxq "$input" "/proc/$pid/cmdline" 2>/dev/null || continue
            rss=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status" 2>/dev/null) || continue
            if (( rss > 13 * 1024 * 1024 )); then
                echo "Stopping checker at $rss KiB to preserve runner logs" >&2
                kill -KILL "$pid" || true
                return
            fi
        fi
        (( SECONDS % 30 == 0 )) || continue
        date -u
        awk '/^(MemAvailable|SwapFree):/ {print}' /proc/meminfo
        ps -eo comm,rss,etime,pcpu --sort=-rss | head -n 5 || true
    done
}
monitor_memory &
monitor_pid=$!
trap 'kill "$monitor_pid" 2>/dev/null || true' EXIT

measure() {
    local name=$1 rev=$2
    shift 2
    local count
    local file="results/$name"
    rm -f results/checker.pid
    echo "Checking $name $rev on CPU $cpu"
    # Only perf requires privileges. Drop them before executing the checker.
    /usr/bin/time -f '%e\t%U\t%S\t%M' -o "$file.time" \
        sudo taskset -c "$cpu" perf stat --no-big-num -x , -e instructions:u -- \
        /usr/bin/setpriv --reuid="$(id -u)" --regid="$(id -g)" --clear-groups --reset-env -- \
        /usr/bin/env OPENBLAS_NUM_THREADS=1 LEAN_JL_PROGRESS=1 \
        /bin/sh -c 'echo $$ > results/checker.pid; exec "$@"' sh "$@" "$input" 2>&1 | tee "$file.log"
    count=$(awk -F, '$3=="instructions:u" && $1~/^[1-9][0-9]*$/ && $5+0>=99.99 {print $1}' "$file.log")
    [[ $count =~ ^[1-9][0-9]+$ ]]
    printf '%s\t%s\t%s\t%s\n' "$name" "$rev" "$count" "$(cat "$file.time")" | tee -a results/counts.tsv
}

check_lean() {
    local name=$1 project=$2
    measure "$name" "$(git -C "$project" rev-parse HEAD)" "$(command -v julia)" \
        --heap-size-hint=4G -O3 --min-optlevel=3 --inline=yes --startup-file=no --threads=1 --project="$project" "$project/bin/check.jl"
}

check_lean candidate "$root"
measure hyperlean "$HYPERLEAN_SHA" "$RUNNER_TEMP/hyperlean/target/release/hyperlean" -j 1
check_lean base "$RUNNER_TEMP/base"
measure nano-lean "$NANO_SHA" "$RUNNER_TEMP/nano/target/release/nl-fast" -j 1 --import-threads 1 --no-cache
# Reverse the order with fresh processes so the base and candidate have
# equal sample counts on the same CPU, including when the difference is small.
check_lean base-repeat "$RUNNER_TEMP/base"
measure hyperlean-repeat "$HYPERLEAN_SHA" "$RUNNER_TEMP/hyperlean/target/release/hyperlean" -j 1
check_lean candidate-repeat "$root"
echo "$EXPORT_SHA  Mathlib.ndjson" | sha256sum -c -
{
    echo "### Full Mathlib on logical CPU $cpu"
    echo
    echo '| Checker | Commit | Retired instructions | Wall s | CPU s | Peak MiB |'
    echo '| --- | --- | ---: | ---: | ---: | ---: |'
    awk 'NR>1 {printf "| %s | %.12s | %s | %s | %.2f | %.1f |\n", $1,$2,$3,$4,$5+$6,$7/1024}' results/counts.tsv
    echo
    echo "Export SHA-256 $EXPORT_SHA"
} >> "$GITHUB_STEP_SUMMARY"
echo 'measured=true' >> "$GITHUB_OUTPUT"
