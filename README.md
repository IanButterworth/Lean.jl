# Lean.jl

Lean.jl is a Lean kernel checker written in Julia. It checks declarations from
`leanexport` NDJSON using normalization by evaluation.

Lean.jl has checked the complete Lean 4.36.0 Init, Std, and Mathlib exports.
See [Lean Kernel Arena PR #430](https://github.com/leanprover/lean-kernel-arena/pull/430)
for the Arena submission.

## Quick start

Lean.jl requires Julia 1.12.6 or later.

On ARM64 or x86-64 Linux, enter the Nix development shell from the repository
root. It provides Julia 1.14.0-beta2, elan, and perf. To produce an input, use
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

## Single-thread benchmarks

Both checkers verified the same complete Mathlib export in fresh processes
pinned to one ARM64 core. Lean.jl used `-O3 --min-optlevel=3 --inline=yes`
and a prebuilt package image. nano-lean 0.4.6 was built with profile-guided
optimization and ran with its cache disabled.

| Checker | Lean.jl revision | Julia | Retired user-space instructions |
| --- | --- | --- | ---: |
| Lean.jl | `b81b9a7c8c` | 1.14.0-beta2 | 306,994,215,903 |
| nano-lean 0.4.6 (paired run) | `b81b9a7c8c` | — | 338,324,182,509 |
| Lean.jl | `b81b9a7c8c` | 1.13.4 | 318,529,163,227 |

In the Julia 1.14.0-beta2 comparison, Lean.jl retired 9.26% fewer instructions
than nano-lean. The separate Julia 1.13.4 run remains above the 310 billion
instruction target.

## JuliaLean verification

Lean.jl `f31df18158` checked the complete 4.95 GB JuliaLean `julia-base` export
(Lean 4.34.1) in 47 min 59 s on one thread. Revision `a1d516be5e` passed seven
reduced JuliaLean exports; it has not been tested on the full JuliaLean export.
