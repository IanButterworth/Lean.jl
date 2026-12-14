# One row per concrete judgment. Slot 1 is the empty context and the unit
# premise. Context extension is a row too: no body may read unchecked locals.
struct MatrixDecl
    name::Int32
    params::Int32
    ty::Int32
    body::Int32
    kind::String
    data::Union{ConstantFields, Dict{String, Any}}
    line::Int
    registers::Bool
end

struct RuleRow
    term::Int32
    owner::Int
    depth::Int
    extend::Bool
end

# Each row of the three incidence matrices has one unit entry. Store just
# its column. Multiplication over any carrier then reduces to a gather.
struct PremiseMap
    columns::Matrix{Int}
end
function project!(dest::Matrix{T}, p::PremiseMap, rows, source::Vector{T}, indices = eachindex(rows)) where {T}
    for i in indices
        row = rows[i]
        for k in 1:3
            dest[k, i] = source[p.columns[k, row]]
        end
    end
    return dest
end

# Capped finite costs remain distinct from infinity even for a syntax DAG
# whose unshared derivation tree has exponentially many nodes.
const NO_DERIVATION = typemax(UInt64)
const MAX_WORK = NO_DERIVATION - 1
function premiseproduct(x::UInt64, y::UInt64, weight::UInt64)
    if x == NO_DERIVATION || y == NO_DERIVATION
        return NO_DERIVATION
    end
    return min(x + UInt128(y) + weight, UInt128(MAX_WORK)) % UInt64
end

# The context is a guard, not an extra copy of the derivation of the
# domain. The explicit extension premise already charges for that domain.
struct Judgment
    ty::Value
    scope::Env
    cost::UInt64
    level::Int32
end
Judgment(ty, scope, cost) = Judgment(ty, scope, cost, Int32(0))
const UNIT_JUDGMENT = Judgment(NONE, EMPTY, 0)
const FAILED_JUDGMENT = Judgment(NONE, EMPTY, NO_DERIVATION)

struct RulePlan
    rules::Vector{RuleRow}
    inputs::PremiseMap
    layers::Vector{Vector{Int}}
    roots::Vector{Tuple{Int, Int}}
    seeds::Vector{Tuple{Int, Judgment}}
end

# Only retain closed judgments across batches. The checked environment
# grows monotonically, but the value store may recycle its handles.
struct ClosedColumn
    term::Int32
    params::Int32
    epoch::UInt32
    ty::Value
    cost::UInt64
end
struct ClosedColumns
    cells::Vector{ClosedColumn}
    mask::Int
end
# Evict by slot on primary workers as well. Matching still checks the full key.
ClosedColumns() = ClosedColumns(ClosedColumn[], (1 << 20) - 1)
# A secondary lane is short-lived and may first see a very large syntax ID.
# Collisions can evict a seed, never alias two expressions.
function lanecolumns()
    return ClosedColumns(ClosedColumn[], (1 << 17) - 1)
end
function columnslot(cache, id)
    return 1 + ((Int(id) - 1) & cache.mask)
end
function seedcolumn(cache, id, params, epoch)
    slot = columnslot(cache, id)
    if slot <= length(cache.cells)
        cell = cache.cells[slot]
        if cell.term == id && cell.params == params && cell.epoch == epoch
            return Judgment(cell.ty, EMPTY, cell.cost)
        end
    end
    return FAILED_JUDGMENT
end

function storecolumn!(cache, id, params, epoch, value)
    cells = cache.cells
    slot = columnslot(cache, id)
    if slot > length(cells)
        n = length(cells)
        resize!(cells, max(slot, 2n, 16))
        fill!(@view(cells[(n + 1):end]), ClosedColumn(0, 0, 0, NONE, 0))
    end
    cells[slot] = ClosedColumn(id, params, epoch, value.ty, value.cost)
    return nothing
end

# Hash-cons by syntax, lexical context and universe parameters. All columns
# in one block see exactly the same frozen declaration environment.
struct RuleBuilder
    keys::Dict{Tuple{Int32, Int, Int32}, Int}
    cache::ClosedColumns
    seeds::Vector{Tuple{Int, Judgment}}
    contexts::Dict{NTuple{4, Int}, Int}
    rules::Vector{RuleRow}
    parents::Vector{NTuple{3, Int}}
    heights::Vector{Int}
    layers::Vector{Vector{Int}}
end
function RuleBuilder(cache)
    rules = [RuleRow(0, 0, 0, false)]
    return RuleBuilder(Dict(), cache, Tuple{Int, Judgment}[], Dict(), rules, [(1, 1, 1)], [0], Vector{Int}[])
end

# Forward substitution on the strictly triangular max-plus dependency matrix.
function emitrow!(b::RuleBuilder, rule::RuleRow, ctx, left, right)
    h = 1 + max(b.heights[ctx], b.heights[left], b.heights[right])
    if h > length(b.layers)
        push!(b.layers, Int[])
    end
    push!(b.heights, h)
    push!(b.rules, rule)
    push!(b.parents, (ctx, left, right))
    row = length(b.rules)
    push!(b.layers[h], row)
    return row
end

function planterm!(b, e, owner, params, id::Int32, context)::Int
    node = e.nodes[id]
    ctx = isclosed(node) ? 1 : context
    key = (id, ctx, leveldependent(node) ? params : IDSUB)
    known = get(b.keys, key, 0)
    if known != 0
        return known
    end
    if ctx == 1
        seed = seedcolumn(b.cache, id, key[3], e.store.lookup_epoch)
        if !isnone(seed.ty)
            return b.keys[key] = seedrow!(b, seed)
        end
    end
    depth = b.rules[ctx].depth
    row = RuleRow(id, owner, depth, false)
    left, right = planpremises!(b, e, row, params, ctx, node)
    return b.keys[key] = emitrow!(b, row, ctx, left, right)
end

function seedrow!(b, seed)
    push!(b.heights, 0)
    push!(b.rules, b.rules[1])
    push!(b.parents, (1, 1, 1))
    push!(b.seeds, (length(b.rules), seed))
    return length(b.rules)
end

# Domains with the same judgment and the same parent share one local.
# Key by whether the bound slot is read. A let also keys by its value.
function contextrow!(b, row, ctx, domain, value, reads)
    key = (ctx, domain, value, Int(reads))
    known = get(b.contexts, key, 0)
    if known != 0
        return known
    end
    binder = RuleRow(row.term, row.owner, row.depth + 1, true)
    return b.contexts[key] = emitrow!(b, binder, ctx, domain, value)
end

function planpremises!(b, e, row, params, ctx, n)::Tuple{Int, Int}
    owner = row.owner
    if n.tag == App
        return planterm!(b, e, owner, params, n.a, ctx), planterm!(b, e, owner, params, n.b, ctx)
    elseif n.tag in (Lam, Pi, LetTerm)
        domain = planterm!(b, e, owner, params, n.a, ctx)
        value = n.tag == LetTerm ? planterm!(b, e, owner, params, n.b, ctx) : 1
        body = n.tag == LetTerm ? n.c : n.b
        inner = contextrow!(b, row, ctx, domain, value, readszero(e.nodes[body]))
        return inner, planterm!(b, e, owner, params, body, inner)
    elseif n.tag in (Proj, Annot)
        child = n.tag == Proj ? n.c : n.a
        return planterm!(b, e, owner, params, child, ctx), 1
    end
    return 1, 1
end

function ruleplan(e, declarations, cache = ClosedColumns())
    b = RuleBuilder(cache)
    roots = Tuple{Int, Int}[]
    for (i, d) in enumerate(declarations)
        ty = planterm!(b, e, i, d.params, d.ty, 1)
        body = d.body == 0 ? 1 : planterm!(b, e, i, d.params, d.body, 1)
        push!(roots, (ty, body))
    end
    columns = Matrix{Int}(undef, 3, length(b.rules))
    for (j, p) in enumerate(b.parents)
        columns[1, j], columns[2, j], columns[3, j] = p
    end
    return RulePlan(b.rules, PremiseMap(columns), b.layers, roots, b.seeds)
end

# A substitution matrix has a single finite column per request. Identical
# Pi closures applied to identical semantic arguments share that column.
struct SubstitutionMap
    slots::Dict{Tuple{Value, Value}, Int}
    values::Vector{Value}
    columns::Vector{Int}
end
function SubstitutionMap(width)
    return SubstitutionMap(Dict(), [NONE], ones(Int, width))
end
function substitute!(s::SubstitutionMap, e, i, pi, arg)
    key = (pi, arg)
    column = get(s.slots, key, 0)
    if iszero(column)
        push!(s.values, instpi(e, pi, arg))
        column = s.slots[key] = length(s.values)
    end
    s.columns[i] = column
    return nothing
end
