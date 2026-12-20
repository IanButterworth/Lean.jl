# Lean.jl

Lean.jl is a Lean kernel checker written in Julia. It checks declarations from
`leanexport` NDJSON using normalization by evaluation.

Lean.jl checks Lean 4.38.0-rc1 exports, including the complete Mathlib library.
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

The downloadable suite omits large exports such as Mathlib. Its contents
change during a round. To reproduce a run, retain the archive and its SHA-256.

## Full Mathlib benchmark

Lean.jl retired **252.503 billion user-space instructions** on the complete
Lean 4.38.0-rc1 Mathlib export, 1.50% fewer than HyperLean and 24.14% fewer
than nano-lean. HyperLean used less CPU time and memory.

| Checker | Revision | Instructions (billions) | Wall time (s) | CPU time (s) | Peak RSS (GiB) |
| --- | --- | ---: | ---: | ---: | ---: |
| Lean.jl | `faf28fc5` | 252.503 | 127.28 | 126.20 | 10.48 |
| HyperLean | `cecaeb32` | 256.347 | 89.79 | 86.37 | 3.53 |
| nano-lean | `6d2c5a9a` | 332.836 | 91.50 | 89.75 | 5.42 |

This [project CI run](https://github.com/tani/Lean.jl/actions/runs/50612362549)
used Julia 1.14.0-beta2 and three Intel Xeon 6975P-C runners. Each runner
pinned fresh single-threaded processes to one logical CPU. Lean.jl and
HyperLean ran twice in opposite order. nano-lean ran once with its cache
disabled. The table reports mean counts and times and the largest peak RSS.

The [benchmark script](bench/full-mathlib.sh) measures `perf stat -e instructions:u`
from process startup through import and checking, including Julia JIT compilation.
Package precompilation happens before measurement. The
[workflow](.github/workflows/mathlib.yml) pins the input checksum and checker revisions.

## JuliaLean verification

Lean.jl `f31df18158` checked the complete 4.95 GB JuliaLean `julia-base` export
(Lean 4.34.1) in 47 min 59 s on one thread. Revision `a1d516be5e` passed seven
reduced JuliaLean exports; it has not been tested on the full JuliaLean export.
