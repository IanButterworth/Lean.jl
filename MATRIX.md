# Experimental matrix checker

`Lean.matrixcheck(path)` or `Lean.matrixcheck(io)` verifies a Lean export and
returns a named tuple of counters. `Lean.Verdict` has the usual codes. The
ordinary CLI and `Lean.check` retain their current implementation.

```sh
julia --project=. --threads=4 -e 'using Lean; @show Lean.matrixcheck(ARGS[1])' Init.ndjson
julia --project=. --threads=4 -e 'using Pkg; Pkg.test(; julia_args=["--threads=4"])'
julia --project=. --threads=1 bench/matrix.jl
julia --project=. --threads=4 bench/matrix.jl
julia --project=. --threads=4 bench/matrix.jl Init.Prelude.ndjson
```

Without arguments the benchmark builds 96 independent conversion problems.
Each compares two encodings of the same 1,024-fold iteration of an opaque
function, with a distinct starting value. With paths it reads each file
through both APIs. It warms both checkers, checks the accepted group count,
alternates order, and reports median wall times including parsing. Startup,
initial compilation and the GC requested before each timed call are excluded.
Use the separate Arena benchmark for retired instruction counts.

## Fused verification

Both APIs use the same declaration waves. `Lean.matrixcheck` operates on
tiles of declaration roots. `Lean.matrixtrace` is the diagnostic API for
explicit inference layers and derivation costs. It accepts a path or an IO
and returns the previous detailed counters. Each API checks the input once.

For a tile of \(n\) declarations let \(u_j\) enumerate the distinct pairs of
type expression ID and ordered universe parameter list ID. Define the
\(n\times |u|\) matrix \(P\) by \(P_{ij} = [u_j=(T_i,\ell_i)]\).
Each row is one-hot. `RootTile.columns` stores the selected column of each
row, so a product is a gather, with no dense array or numerical rounding.

1. Intern the pairs and run checked sort inference once per distinct key.
   The bank stores the syntax ID and the resulting universe level ID.
2. Apply \(P\) to the levels. Require level zero on each theorem row,
   including when another kind of declaration shares its type.
3. Apply \(P\) to the type IDs and check every present body against its
   selected type. Matching lambda and Pi domains can reuse a checked
   domain. Axioms have no body. Definitional equality and dependent
   substitution run inside the existing `sortof` and `checkvalue` kernels.
4. Join workers and install the checked declarations. No pending definition
   is available to reduction within its own wave.

The fused path avoids constructing a rule table, context map, substitution
map and tree costs for every internal node of a proof. It still computes
the max-plus dependency product and the type incidence projections. A single
proof's internal reductions run sequentially in this path. This is a CPU
experiment with no formal equivalence proof for either implementation.

The sort owner resumes its remaining step budget and adaptive conversion
mode for its body. A duplicate uses a fresh declaration budget as on a cache
hit. Only persistent IDs cross the stage boundary. Recycling temporary
semantic handles between columns is safe. Invalid inputs with multiple
errors may report a different first error. Resource limits can also depend
on memoization and order.

## Declaration waves

Let \(A_{ij}=1\) if declaration \(i\) references pending declaration \(j\)
in its type or value and \(-\infty\) otherwise. The import pass checks each
reachable constant before reserving the new name. It rejects forward and
self references, earlier unsafe names and duplicate declarations, including
aliases. The pending part of \(A\) is therefore strictly lower triangular
in input order. Compute the max-plus recurrence

\[
 h_i = \max\{1,\max_j(A_{ij}+h_j)\}.
\]

`termheight!` and `producerheight!` factor this product through the shared
syntax DAG. The maximum for each subexpression is memoized. Already checked
producers contribute height zero to the term. After a slice is committed,
all positive term heights used in it become zero. Equal heights constitute
a wave. For input ordered as 513 independent chains of length five this
yields five waves of 513 declarations each.

An inductive group requests only the transitive predecessors of its types,
constructors, recursors and rule bodies. Its mutually scoped names stay
under the existing group checker. Unrelated work remains pending across
the group. Quotients, unsafe records, first-time string infrastructure and
native operation registration preserve their original visibility boundaries.
Projections and natural literals require already validated infrastructure.
This gives the earliest layers within each requested dependency closure.
It does not optimize over all possible placements of special groups.

## Explicit inference in `Lean.matrixtrace`

A row identifies a syntax ID, a lexical context and the universe parameters.
Closed terms ignore the context, and level-independent terms ignore the
parameter list. Context extension checks the domain and any let value
before exposing a local. Slot 1 supplies the empty context and null premise.
Each non-seed row has height one plus the maximum height of its premises.
Rows of the same height form a layer. Once a tile is solved, its declaration
roots must pass the sort, theorem and body checks before publication.

| Stage | Operation | Code |
| --- | --- | --- |
| Projection | Gather \(P_\Gamma X,P_1 X,P_2 X\) from the judgment table | `project!` |
| Ordered premise product | Sum costs with multiplicity, mask invalid contexts and preserve infinity | `liftcolumns!` |
| Local rules | Create locals, infer leaves, form Π and λ, check projections and domains | `constrain!` |
| Dependent substitution | Evaluate distinct pairs of Π closure and argument, then gather their results | `specialize!` |
| Scatter | Write the completed layer to its unique table rows | `solvelayers!` |

Each incidence matrix stores one column index per row. Together these form
a \(3\times N\) array. Multiplication by a one-hot row works for integers,
costs and opaque kernel handles. The test compares this implementation to
ordinary dense matrix products. The substitution graph is built online
because the Π closure is available only after its premises have been solved.
Its columns refer to a bank of unique semantic instantiations within a block.

For a fixed syntax-directed rule with local weight \(w_i\), the lifted
premise coordinate for \((p,q)\) is \(x_p+x_q\). The corresponding row
selects that coordinate with weight \(w_i\) if the local side conditions
hold, and infinity otherwise. Syntax costs one, context extensions cost
zero. A repeated premise contributes twice to tree cost and occupies one
shared judgment row. Finite costs saturate at \(2^{64}-2\), reserving
\(2^{64}-1\) for failure. This is the single-rule specialization of the
tropical construction. The implementation never enumerates all possible
derivations or searches for a minimum over competing rules.

## Parallel execution and limits

For a wave of size `n`, the default Julia pool runs up to `ceil(n/16)`
workers. Each starts with a tile of at most 64 declarations and claims more
tiles via an atomic cursor. Each tile has exactly one writer. A worker
reuses its private value store and universe interning across a slice.
Workers join before publication. The explicit trace also distributes
projection and cost products for a layer of at least 1,024 rows in tiles
of 512. In that API, cached seeds match term, parameter list and store epoch.

The syntax DAG uses fixed triples for premise selection and dense kernel
name IDs for producer lookup. Common free-variable masks have a direct
index into the fact bank. The mask must reconstruct the exact support
depth. All other triples still use a full key comparison.

| Counter | Meaning |
| --- | --- |
| `groups`, `barriers` | All checked declaration groups and those handled by the special-group path |
| `batches`, `lanes` | Number of ordinary waves and maximum number of workers assigned to one wave |
| `mean`, `peak` | Mean and maximum number of independent ordinary declarations per wave |
| `parallel` | Ordinary declarations in waves assigned to at least two workers |
| `sorts`, `reused` (fused) | Distinct type keys summed over tiles and remaining type references |
| `bodies` (fused) | Number of ordinary bodies checked |
| `width` (fused) | Maximum declarations in one tile |
| `judgments` (trace) | Fresh syntax judgments across blocks, excluding extension rows and cached seeds |
| `substitutions` (trace) | Sum of the distinct Π and argument pairs within each block |
| `height`, `width` (trace) | Maximum layer count and maximum rows in one layer of a worker block |

Wave widths measure available work. They do not measure simultaneous execution
or speedup. Judgment counts can vary with tile assignment. Workers can repeat shared subterms
and require additional copies of universe data. A narrow dependency chain
offers little parallelism, even with abundant memory.
