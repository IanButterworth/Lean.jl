# Lean.jl

Lean.jl is a Lean kernel checker written in Julia. It checks declarations from
`leanexport` NDJSON using a closure-based type checker. The checker walks
application spines, specializes recurring type comparisons to small programs,
and uses reduction and conversion for the remaining equality obligations.

This branch targets Lean 4.38.0-rc1 exports. The historical Arena and CI results below refer to their linked revisions.
See the [Lean Kernel Arena submission](https://github.com/leanprover/lean-kernel-arena/pull/509)
and the [architecture overview](ARCHITECTURE.md).

## Quick start

Lean.jl requires Julia 1.12.6 or later.

On ARM64 or x86-64 Linux, enter the Nix development shell from the repository
root. It provides Julia 1.14.0-rc1, elan, and perf. To produce an input, use
Lean 4.38.0-rc1's `leanexport` (NDJSON format 3.2.0). The checker also reads
format 3.1.0 from earlier toolchains.

```sh
nix develop
elan run leanprover/lean4:v4.38.0-rc1 leanexport Init > Init.ndjson
julia --project=. bin/check.jl Init.ndjson
```

Omit the filename to read from standard input. Exit codes `0`, `1`, `2`,
and `3` indicate acceptance, rejection, an unsupported case or resource
limit, and an internal error, respectively.

The same check from a `julia --project=.` session:

```julia-repl
julia> using Lean

julia> Lean.check("Init.ndjson")
```

`Lean.check` returns the number of declaration groups checked and throws
`Lean.Verdict` for rejected or unsupported exports. It also accepts an open
`IO` stream, which remains open after the call. Use `?Lean.check` for details.
The first import builds a package image with native code for common checking paths.
Julia compiles any remaining specializations as needed.

## Replaying the Arena suite

Download the current public suite into an empty directory and run both
verdict classes. A decline or an unexpected verdict fails the test.

```sh
suite=$(mktemp -d)
curl -fL https://arena.lean-lang.org/lean-arena-tests.tar.gz -o "$suite/suite.tar.gz"
tar -xzf "$suite/suite.tar.gz" -C "$suite"
julia --startup-file=no --project=. test/arena.jl "$suite"
```

The [Arena PR run](https://github.com/leanprover/lean-kernel-arena/actions/runs/50618358520/job/156190594373)
matched all 445 required verdicts. Another 11 cases allowed either verdict.
There were no errors, timeouts or declines.

The downloadable suite omits large exports such as Mathlib. Its contents
change during a round. To reproduce a run, retain the archive and its SHA-256.

## Local instruction counts

On x86-64 Linux with DynamoRIO and its sample clients installed, run

```sh
bench/dynamorio.sh /opt/DynamoRIO 2 Init.ndjson . /path/to/another/checkout
```

Choose an available logical CPU in place of 2. The script precompiles each
checkout separately, then counts execution from Julia startup through a
successful check. It records input SHA-256, Julia and DynamoRIO versions,
and checkout revisions. The sample client counts dynamic instructions by
basic block. Use the same client and toolchain for both checkouts. Arena
and the full CI comparison use hardware counters with different semantics.

## Historical full Mathlib benchmark

On Julia 1.14.0-rc1, Lean.jl retired **253.324 billion user-space instructions**
to check the complete Lean 4.38.0-rc1 Mathlib export. This was 1.18% fewer
than HyperLean and 23.86% fewer than nano-lean. HyperLean used less CPU time
and memory.

| Checker | Revision | Instructions (billions) | Wall time (s) | CPU time (s) | Peak RSS (GiB) |
| --- | --- | ---: | ---: | ---: | ---: |
| Lean.jl | `8d986bd6` | 253.324 | 124.69 | 123.60 | 10.46 |
| Lean.jl before the conversion change | `509f78f0` | 253.397 | 120.74 | 119.55 | 10.45 |
| HyperLean | `cecaeb32` | 256.347 | 88.85 | 85.35 | 3.53 |
| nano-lean | `6d2c5a9a` | 332.702 | 88.87 | 86.84 | 5.41 |

This [project CI run](https://github.com/tani/Lean.jl/actions/runs/50617846892/job/156188843012)
pinned fresh single-threaded processes to the same logical CPU on one Intel
Xeon 6975P-C runner. Both Lean.jl revisions and HyperLean ran twice in
opposite order. nano-lean ran once with its cache disabled. The table reports
mean counts and times and the largest peak RSS.

An [earlier run](https://github.com/tani/Lean.jl/actions/runs/50612362549)
with Julia 1.14.0-beta2 averaged 252.503 billion instructions across three
runners. Both the Julia version and the runner sample changed. The two
Lean.jl rows above isolate the checker change on rc1.

The [benchmark script](bench/full-mathlib.sh) measures `perf stat -e instructions:u`
from process startup through import and checking, including Julia JIT compilation.
Package precompilation happens before measurement. The
[workflow](.github/workflows/mathlib.yml) pins the input checksum and checker revisions.

## JuliaLean verification

Lean.jl `f31df18158` checked the complete 4.95 GB JuliaLean `julia-base` export
(Lean 4.34.1) in 47 min 59 s on one thread. Revision `a1d516be5e` passed seven
reduced JuliaLean exports; it has not been tested on the full JuliaLean export.
