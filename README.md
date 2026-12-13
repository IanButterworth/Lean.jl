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
Lean 4.36.0's `leanexport` (NDJSON format 3.1.0).

```sh
nix develop
elan run leanprover/lean4:v4.36.0 leanexport Init > Init.ndjson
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

## Build a Lean project from Julia

Run Julia with Lean.jl available in a trusted Lake project, for example the
directory created by `lake new demo` with Lean 4.36.0. Put `lake` on `PATH`.
When using elan, the project's `lean-toolchain` selects the toolchain.

```julia
using Lean

p = Lean.build()                    # build the default targets
Lean.build(p, "+Demo.Basic:olean")  # request a specific module facet
Lean.build(p, "--no-build")         # fail if anything needs rebuilding

lean"""
import Demo
#eval hello
"""

m = Lean.import_module(p, "Demo", "hello")
haskey(m, "hello")                  # true
Lean.check(p, "Demo", "hello")      # check again and return only the group count
```

From another directory, use `p = Lean.build(; dir = "path/to/demo")` or
construct `Lean.Project("path/to/demo")` without building. Each positional
string is one argument to `lake build`. For example, `Lean.build("Mathlib")`
builds the Mathlib target in the current project. Lake handles dependencies,
incremental builds and native compilation.

The `lean"..."` literal uses the current directory. For a specific project or
dynamic source, use `Lean.elaborate(p, "import Demo\n#check hello")`. Each call
starts a fresh `lake env lean --stdin` process. Both `build` and `elaborate`
accept `stdout` and `stderr` streams and throw `ProcessFailedException` on
nonzero exit. Lake projects and Lean snippets can execute arbitrary code.

Julia kernel verification is explicit. Rebuild after changing sources, then
use `Lean.import_module` to stream the built module from `lake env leanexport`
into a fresh Julia kernel. Pass fully qualified names to check just those
declarations and their dependencies. Omitting the names includes the entire
module and its imports, which can be large. The returned snapshot retains
the checked environment and its group count (`m.groups`). A requested name
missing from the checked export raises `ArgumentError`.

The standalone NDJSON checker and its package tests require only Julia.
Run the additional integration tests from the Lean.jl repository with
`julia --startup-file=no --project=. test/lake.jl` and Lean 4.36.0 on `PATH`.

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
