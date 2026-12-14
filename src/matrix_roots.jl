# Type and sort IDs survive a fused stage boundary. They belong to persistent
# tables, independent of the recyclable semantic store. Each row of P selects
# the checked type for one declaration, including its universe parameters.
struct CertifiedType
    ty::Int32
    level::Int32
end
struct RootTile
    index::Dict{Tuple{Int32, Int32}, Int}
    columns::Vector{Int}
    types::Vector{CertifiedType}
    budgets::Vector{ColumnBudget}
end
RootTile() = RootTile(Dict{Tuple{Int32, Int32}, Int}(), Int[], CertifiedType[], ColumnBudget[])
struct RootResult
    sorts::Int
    bodies::Int
    width::Int
end
lanecache(::RootTile) = RootTile()
lanecache(::ClosedColumns) = lanecolumns()

# Bound per-lane caches, including on the importing worker. No handles
# survive a reset except interned syntax, parameters and universe levels.
function startroot!(e, d)
    if retained(e) > 1 << 18
        resetvalues!(e)
    end
    startdeclaration!(e)
    e.paramsid = d.params
    e.params = e.parameterlistsbyid[d.params]
    return nothing
end

function rootsorts!(e, decls, t)
    empty!(t.index)
    empty!(t.types)
    empty!(t.columns)
    empty!(t.budgets)
    for d in decls
        try
            rootsort!(e, t, d)
        catch err
            matrixerror(err, d.line)
        end
    end
    return nothing
end

# Fuse the internal syntax rows into the kernel's checked inference
# operations. A duplicate type contributes no new work to this column.
function rootsort!(e, t, d)
    key = (d.ty, d.params)
    slot = get(t.index, key, 0)
    if iszero(slot)
        startroot!(e, d)
        level = sortof(e, d.ty, EMPTY, IDSUB, true)
        push!(t.types, CertifiedType(d.ty, level))
        push!(t.budgets, ColumnBudget(e.fuel, e.alpha))
        slot = t.index[key] = length(t.types)
    else
        push!(t.budgets, ColumnBudget(ALPHA_ADAPTIVE_STEPS, false))
    end
    push!(t.columns, slot)
    return nothing
end

# Apply the theorem mask to P * levels before exposing any type to a body.
function checkprops!(e, decls, t)
    for (i, d) in enumerate(decls)
        level = t.types[t.columns[i]].level
        if d.kind == "thm" && !ueq(e.universes, level, ZERO)
            matrixerror(Verdict(1, "theorem type is not a proposition"), d.line)
        end
    end
    return nothing
end

function checkbodies!(e, decls, t)
    count = 0
    for (i, d) in enumerate(decls)
        if !iszero(d.body)
            startroot!(e, d)
            budget = t.budgets[i]
            e.fuel, e.alpha = budget.fuel, budget.alpha
            e.itehead = e.alpha ? e.ite[1] : Int32(0)
            try
                checkvalue(e, d.body, t.types[t.columns[i]].ty)
            catch err
                matrixerror(err, d.line)
            end
            count += 1
        end
    end
    return count
end

function solveblock!(e, decls, t::RootTile)
    rootsorts!(e, decls, t)
    checkprops!(e, decls, t)
    bodies = checkbodies!(e, decls, t)
    return RootResult(length(t.types), bodies, length(decls))
end

function blocksummary(results::Vector{RootResult})
    sorts = sum(r -> r.sorts, results; init = 0)
    return (;
        sorts, bodies = sum(r -> r.bodies, results; init = 0),
        reused = sum(r -> r.width, results; init = 0) - sorts,
        width = maximum(r -> r.width, results; init = 0),
    )
end
