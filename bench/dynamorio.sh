#!/usr/bin/env bash
# Count user-space instructions from Julia startup through kernel exit.
# Usage: bench/dynamorio.sh DYNAMORIO_ROOT CPU EXPORT [PROJECT ...]
set -euo pipefail
if (( $# < 3 )); then
    echo "usage: $0 DYNAMORIO_ROOT CPU EXPORT [PROJECT ...]" >&2
    exit 2
fi
dr=$(realpath "$1")
cpu=$2
input=$(realpath "$3")
shift 3
if (( $# == 0 )); then set -- .; fi
export OPENBLAS_NUM_THREADS=1
julia=$(command -v julia)
options=(-O3 --min-optlevel=3 --inline=yes --startup-file=no --threads=1)
log=$(mktemp)
trap 'rm -f "$log"' EXIT
sha256sum "$input" >&2
"$julia" --version >&2
"$dr/bin64/drrun" -version >&2
printf 'project\tcommit\tinstructions\n'
for project in "$@"; do
    project=$(realpath "$project")
    rev=$(git -C "$project" rev-parse HEAD)
    if [[ -n $(git -C "$project" status --porcelain -- src bin Project.toml) ]]; then
        rev+=-dirty
    fi
    "$julia" "${options[@]}" --project="$project" -e 'using Lean'
    taskset -c "$cpu" "$dr/bin64/drrun" -quiet -c "$dr/samples/bin64/libinscount.so" -- \
        "$julia" "${options[@]}" --project="$project" "$project/bin/check.jl" "$input" 2>&1 | tee "$log" >&2
    count=$(awk '/^Instrumentation results: [0-9]+ instructions executed/ {print $3}' "$log")
    [[ $count =~ ^[1-9][0-9]*$ ]]
    printf '%s\t%s\t%s\n' "$project" "$rev" "$count"
done
