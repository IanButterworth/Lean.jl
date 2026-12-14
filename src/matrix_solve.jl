# The rule matrix is factored by height. Project the inputs of a whole
# layer, check its local constraints, specialize the codomains, then scatter.
struct MatrixLayer
    inputs::Matrix{Judgment}
    costs::Vector{UInt64}
    outputs::Vector{Judgment}
    applications::Vector{Int}
    substitution::SubstitutionMap
end
function MatrixLayer(width)
    inputs = Matrix{Judgment}(undef, 3, width)
    return MatrixLayer(inputs, zeros(UInt64, width), fill(FAILED_JUDGMENT, width), Int[], SubstitutionMap(width))
end

# A column may resume in another layer. Keep the kernel's step budget and
# adaptive reduction state specific to its declaration throughout the solve.
struct ColumnBudget
    fuel::Int
    alpha::Bool
end
mutable struct MatrixState
    const decls::Vector{MatrixDecl}
    const budgets::Vector{ColumnBudget}
    owner::Int
end
function MatrixState(decls)
    return MatrixState(decls, fill(ColumnBudget(ALPHA_ADAPTIVE_STEPS, false), length(decls)), 0)
end
function activate!(e, state, owner, depth)
    e.depth = depth
    if state.owner == owner
        return
    end
    if state.owner != 0
        state.budgets[state.owner] = ColumnBudget(e.fuel, e.alpha)
    end
    state.owner = owner
    e.paramsid = state.decls[owner].params
    e.params = e.parameterlistsbyid[e.paramsid]
    budget = state.budgets[owner]
    e.fuel, e.alpha = budget.fuel, budget.alpha
    e.itehead = e.alpha ? e.ite[1] : Int32(0)
    return
end

# Γ, x : A or Γ, x := v : A. A generic local is used even when the
# lambda is applied immediately. Specializing before checking is unsound.
function extendjudgment(e, n, env, a, v, cost)
    level = ensuresort(e, a)
    dom = evaluate(e, n.a, env, IDSUB)
    if n.tag == LetTerm
        if !defeq(e, v, dom)
            return FAILED_JUDGMENT
        end
        x = readszero(e.nodes[n.c]) ? evaluate(e, n.b, env, IDSUB) : UNUSED
    else
        x = readszero(e.nodes[n.b]) ? binderlocal(e, dom) : UNUSED
    end
    return Judgment(dom, pushenv(e, env, x), cost, level)
end

function simpletype(e, row, n, env, a, b)
    if n.tag == Bound
        return boundtype(e, envget(e, env, n.a))
    elseif n.tag == Lam
        return mkbinder(e, true, true, n.b, a.ty, trim(e, env, row.term), IDSUB)
    elseif n.tag == Pi
        e.depth += 1
        codomain = ensuresort(e, b)
        return mksort(e, universe!(e.universes, LIMax, a.level, codomain))
    elseif n.tag == LetTerm
        return b
    elseif n.tag == Proj
        return projtype(e, n.a, n.b, evaluate(e, n.c, env, IDSUB))
    elseif n.tag == Annot
        return a.ty
    end
    return inferleaf(e, n, IDSUB, true)
end

function applicationconstraint!(layer, i, e, env, fun, arg, cost)
    pi = topi(e, fun)
    if !defeq(e, arg, binderdom(e, pi))
        return FAILED_JUDGMENT
    end
    push!(layer.applications, i)
    return Judgment(pi, env, cost)
end

# Lift each ordered premise pair to its tropical product, retaining both
# positions even when the same judgment occurs twice. Γ contributes support.
function liftcolumns!(layer, plan, rows, table, indices)
    inputs = project!(layer.inputs, plan.inputs, rows, table, indices)
    @simd for i in indices
        weight = UInt64(!plan.rules[rows[i]].extend)
        work = premiseproduct(inputs[2, i].cost, inputs[3, i].cost, weight)
        layer.costs[i] = inputs[1, i].cost == NO_DERIVATION ? NO_DERIVATION : work
    end
    return nothing
end

# The gather and tropical product are pure, including for a single wide
# proof. Disjoint output intervals need no locks or per-thread value stores.
const MATRIX_TILE = 512
function liftlayer!(layer, plan, rows, table)
    if length(rows) < 2 * MATRIX_TILE || Threads.nthreads(:default) == 1
        return liftcolumns!(layer, plan, rows, table, eachindex(rows))
    end
    Threads.@threads for first in 1:MATRIX_TILE:length(rows)
        last = min(first + MATRIX_TILE - 1, length(rows))
        liftcolumns!(layer, plan, rows, table, first:last)
    end
    return nothing
end

# A row whose premise is infinite may never call the evaluator on that premise.
function localrule!(e, row, layer, i)
    ctx, a, b = layer.inputs[1, i], layer.inputs[2, i], layer.inputs[3, i]
    cost = layer.costs[i]
    if cost == NO_DERIVATION
        return FAILED_JUDGMENT
    end
    tick!(e)
    n = e.nodes[row.term]
    if row.extend
        return extendjudgment(e, n, ctx.scope, a.ty, b.ty, cost)
    elseif n.tag == App
        return applicationconstraint!(layer, i, e, ctx.scope, a.ty, b.ty, cost)
    end
    return Judgment(simpletype(e, row, n, ctx.scope, a, b.ty), EMPTY, cost)
end

function constrain!(e, state, plan, rows, layer)
    empty!(layer.applications)
    for (i, j) in enumerate(rows)
        row = plan.rules[j]
        activate!(e, state, row.owner, row.depth - Int(row.extend))
        layer.outputs[i] = localrule!(e, row, layer, i)
    end
    return nothing
end

# Construct the finite graph D of substitution and apply D to the bank
# of instantiated values. The Pi handle includes its scope and universes.
function specialize!(e, state, plan, rows, layer)
    s = layer.substitution
    for i in layer.applications
        row = plan.rules[rows[i]]
        activate!(e, state, row.owner, row.depth)
        item = layer.outputs[i]
        pi = item.ty
        arg = e.nodes[row.term].b
        reads = readszero(e.nodes[binderbody(e, pi)])
        x = reads ? evaluate(e, arg, item.scope, IDSUB) : UNUSED
        substitute!(s, e, i, pi, x)
    end
    for i in layer.applications
        result = s.values[s.columns[i]]
        layer.outputs[i] = Judgment(result, EMPTY, layer.outputs[i].cost)
    end
    return nothing
end

function solvelayers!(e, state, plan)
    width = maximum(length, plan.layers; init = 0)
    layer = MatrixLayer(width)
    table = fill(UNIT_JUDGMENT, length(plan.rules))
    for (j, value) in plan.seeds
        table[j] = value
    end
    for rows in plan.layers
        liftlayer!(layer, plan, rows, table)
        constrain!(e, state, plan, rows, layer)
        specialize!(e, state, plan, rows, layer)
        for (i, j) in enumerate(rows)
            table[j] = layer.outputs[i]
        end
    end
    return table, length(layer.substitution.slots)
end

function checkroot!(e, d, ty, body)
    if ty.cost == NO_DERIVATION || body.cost == NO_DERIVATION
        reject("type mismatch in declaration $(d.name)")
    end
    level = ensuresort(e, ty.ty)
    if d.kind == "thm" && !ueq(e.universes, level, ZERO)
        reject("theorem type is not a proposition")
    end
    if d.body != 0 && !defeq(e, body.ty, evaluate(e, d.ty, EMPTY, IDSUB))
        mismatch(d.body)
    end
    return nothing
end

# Carry the original record number across a batch boundary, even if a
# later record triggered the flush inside the NDJSON reader.
struct MatrixFailure <: Exception
    cause::Verdict
end
function matrixerror(err, line)
    cause = located(err, line)
    if cause isa Verdict
        throw(MatrixFailure(cause))
    end
    throw(cause)
end

struct MatrixResult
    judgments::Int
    substitutions::Int
    layers::Int
    width::Int
end

# Copy successful closed columns only after every root passed.
function remembercolumns!(cache::ClosedColumns, e, decls, plan, table)
    count = 0
    for (i, row) in enumerate(plan.rules)
        if row.extend || row.term == 0
            continue
        end
        count += 1
        n = e.nodes[row.term]
        if isclosed(n)
            params = leveldependent(n) ? decls[row.owner].params : IDSUB
            storecolumn!(cache, row.term, params, e.store.lookup_epoch, table[i])
        end
    end
    return count
end

# All tile roots have been checked before another tile can use this store.
# A reset invalidates every previous seed via the store's lookup epoch.
function solveblock!(e, decls, cache::ClosedColumns)
    if retained(e) > 1 << 18
        resetvalues!(e)
    end
    startdeclaration!(e)
    state = MatrixState(decls)
    plan = ruleplan(e, decls, cache)
    try
        table, substitutions = solvelayers!(e, state, plan)
        for (i, (ty, body)) in enumerate(plan.roots)
            activate!(e, state, i, 0)
            checkroot!(e, decls[i], table[ty], table[body])
        end
        judgments = remembercolumns!(cache, e, decls, plan, table)
        width = maximum(length, plan.layers; init = 0)
        return MatrixResult(judgments, substitutions, length(plan.layers), width)
    catch err
        matrixerror(err, decls[max(1, state.owner)].line)
    end
end
