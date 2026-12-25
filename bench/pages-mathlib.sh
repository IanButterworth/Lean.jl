#!/usr/bin/env bash
# Check Mathlib.ndjson once with this checkout and write the measurement as JSON.
# `instructions` is null on VMs without a hardware instruction counter.
set -euo pipefail
export LC_ALL=C
output=$1
cpu=$(awk '/Cpus_allowed_list/ {print $2}' /proc/self/status | cut -d, -f1 | cut -d- -f1)
julia=("$(command -v julia)" -O3 --min-optlevel=3 --inline=yes --startup-file=no --threads=1 --project="$PWD")
"${julia[@]}" -e 'using Lean'

counter='^[1-9][0-9]*,,instructions:u,'
probe=$(sudo perf stat --no-big-num -x , -e instructions:u -- true 2>&1 || true)
prefix=()
if grep -Eq "$counter" <<< "$probe"; then
    # Only perf requires privileges. Drop them before executing the checker.
    prefix=(sudo perf stat --no-big-num -x , -o "$PWD/perf.csv" -e instructions:u --
        /usr/bin/setpriv --reuid="$(id -u)" --regid="$(id -g)" --clear-groups --reset-env --)
fi
/usr/bin/time -f '%e %U %S %M' -o time.txt taskset -c "$cpu" "${prefix[@]}" \
    /usr/bin/env OPENBLAS_NUM_THREADS=1 "${julia[@]}" bin/check.jl "$PWD/Mathlib.ndjson"

instructions=null
if ((${#prefix[@]})); then
    instructions=$(awk -F, '$3 == "instructions:u" && $5 + 0 >= 99.99 {print $1}' perf.csv)
    [[ $instructions =~ ^[1-9][0-9]+$ ]]
fi
read -r wall user system peak < time.txt
jq -n --arg revision "$(git rev-parse HEAD)" --arg julia "$("${julia[0]}" --version)" \
    --arg cpu "$(lscpu | sed -n 's/^Model name: *//p' | head -1)" --argjson instructions "$instructions" \
    --argjson wall "$wall" --argjson user "$user" --argjson system "$system" --argjson peak "$peak" \
    '{$revision, $julia, $cpu, $instructions, wall: $wall, cpu_time: ($user + $system), peak_kib: $peak}' |
    tee "$output"
