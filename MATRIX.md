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

## From the export to a finite operator

1. **Freeze the environment.** Resolve external IDs during import. Queue a
   contiguous run of ordinary declarations whose constant references are
   already available. Encountering an unresolved edge or a string literal
   flushes prior work. Inductive and quotient groups pass through the
   existing checker in order. Unsafe declarations retain their original
   rejection and deferral semantics.
2. **Build concrete judgments.** Intern a syntax ID, a lexical context row
   and the universe parameter list. Closed syntax ignores the context,
   and level-independent syntax ignores the parameter list. A context
   extension checks the domain and any let value before exposing its local.
   A lambda body is checked under a generic local. A beta redex never
   licenses checking the body only at the actual argument.
3. **Stratify.** Slot 1 supplies the empty context and the null premise.
   The context, left premise and right premise are three one-hot incidence
   matrices \(P_\Gamma,P_1,P_2\), each with conclusions on rows. For each
   non-seed row, the max-plus recurrence is
   \(h_i=1+\max(h_{p_\Gamma(i)},h_{p_1(i)},h_{p_2(i)})\).
   Rows of equal height form a layer. Reusable closed judgments have
   height zero. Their parameter list and store epoch must match.
4. **Run a layer.** The stages below run in order. Each stage sees a
   complete input from the preceding stage. No row consumes another row
   of the same layer.
5. **Validate the roots and commit.** Check the declared sort, the Prop
   restriction on theorems and the body's type. Only after every block
   succeeds are declarations and certified primitives installed in source
   order. A failure discards the per-stream environment. A batch can report
   a different failing subterm or detect a different error first.

## One layer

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

The default Julia thread pool executes independent blocks of declarations,
with a target of 16 declarations per worker. Each has private value handles,
universe interning, substitution tables and reduction caches. Blocks can
finish at different times and join before publication. A layer of at least
1,024 rows also distributes the pure projection and cost product in tiles of
512, including inside a single large proof. The mutable semantic operations
within a worker run sequentially.

The existing evaluator computes weak head normal forms, definitional
equality, projection types and individual Π instantiations. This preserves
the direction of conversion checks and avoids taking a transitive closure
of an algorithmic comparison. There is no scalar recheck of completed
ordinary declarations. The scheme is a CPU experiment. Neither a GPU
implementation nor a proof of equivalence to Lean's kernel is included.

| Counter | Meaning |
| --- | --- |
| `groups`, `barriers` | All checked declaration groups and those handled by the special-group path |
| `batches`, `lanes` | Number of ordinary batches and peak number of independent declaration blocks in one batch |
| `judgments` | Fresh syntax judgments across blocks, excluding extension rows and cached seeds |
| `substitutions` | Sum of the distinct Π and argument pairs within each block |
| `height`, `width` | Maximum layer count and maximum rows in one layer of a worker block |

Counts can vary with the partition. More workers can repeat shared subterms
and require additional copies of universe data. A narrow dependency chain
offers little parallelism, even with abundant memory.
