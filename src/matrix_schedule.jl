# Names become visible at their original record. They become usable by the
# evaluator only after the corresponding wave has been checked and installed.
Base.@kwdef mutable struct MatrixStream{C, R}
    pending::NameTable{Int} = NameTable{Int}()
    jobs::Vector{MatrixDecl} = MatrixDecl[]
    visible::BitSet = BitSet()
    ranks::Vector{Int} = Int[]
    heights::Vector{Int32} = Int32[]
    touched::Vector{Int32} = Int32[]
    const waves::Vector{Vector{MatrixDecl}} = Vector{MatrixDecl}[]
    const cache::C = RootTile()
    const results::Vector{R} = RootResult[]
    const sizes::Vector{Int} = Int[]
    strings::Bool = false
    line::Int = 0
    groups::Int = 0
    special::Int = 0
    lanes::Int = 0
    parallel::Int = 0
end
function recordline!(stream::MatrixStream, line)
    return stream.line = line
end

# Fixed-width syntax incidence rows avoid a variable-length tuple at
# every visit. Zero denotes an absent premise, never a node index.
@inline function syntaxcolumns(n)
    z = Int32(0)
    if n.tag == App || n.tag == Lam || n.tag == Pi
        return (n.a, n.b, z)
    elseif n.tag == LetTerm
        return (n.a, n.b, n.c)
    elseif n.tag == Proj
        return (n.c, z, z)
    elseif n.tag == Annot
        return (n.a, z, z)
    end
    return (z, z, z)
end

# Check visibility at first use, never at the end of input. Every reachable
# expression in an ordinary declaration is checked, even in an erased position.
function visibleterm!(s, e, id)::Nothing
    if id == 0 || id in s.visible
        return
    end
    n = e.nodes[id]
    if n.tag == ConstTerm && !haskey(s.pending, n.a) && !haskey(e.declarations, n.a)
        undeclared(e, n.a)
    elseif n.tag == Proj && !haskey(e.structures, n.a)
        reject("projection from non-structure")
    elseif n.tag == NatLit && iszero(first(e.nat))
        decline("natural literal without validated Nat")
    elseif n.tag == StrLit && isempty(e.stringops)
        checkstringdeps!(s, e)
    end
    for child in syntaxcolumns(n)
        visibleterm!(s, e, child)
    end
    push!(s.visible, id)
    return
end

# A literal has implicit references. Validate the string infrastructure
# once, with just the declarations available when the literal was first used.
function checkstringdeps!(s, e)
    drainmatrix!(s, e)
    startdeclaration!(e)
    return stringops!(e)
end

# The maximum producer height of a term is a sparse max-plus reduction
# over its syntax DAG. A known zero remains zero as the environment grows.
function termheight!(s, e, id)::Int
    if iszero(id)
        return 0
    end
    known = s.heights[id]
    if known >= 0
        return known
    end
    n = e.nodes[id]
    s.strings |= (n.tag == StrLit && isempty(e.stringops))
    h = n.tag == ConstTerm ? producerheight!(s, e, n.a) : 0
    for child in syntaxcolumns(n)
        h = max(h, termheight!(s, e, child))
    end
    if h > 0
        push!(s.touched, id)
    end
    return s.heights[id] = h
end

# Every edge points to a strictly earlier declaration, as verified at import.
function producerheight!(s, e, name)::Int
    i = get(s.pending, name, 0)
    if iszero(i)
        return 0
    end
    if !iszero(s.ranks[i])
        return s.ranks[i]
    end
    d = s.jobs[i]
    h = 1 + max(termheight!(s, e, d.ty), termheight!(s, e, d.body))
    if h > length(s.waves)
        push!(s.waves, MatrixDecl[])
    end
    push!(s.waves[h], d)
    return s.ranks[i] = h
end

function prepareheights!(s, e)
    old = length(s.heights)
    resize!(s.heights, length(e.nodes))
    fill!(@view(s.heights[(old + 1):end]), -1)
    return nothing
end

# A completed slice has installed every producer of every visited term.
function finishslice!(s)
    for id in s.touched
        s.heights[id] = 0
    end
    s.strings = false
    empty!(s.touched)
    empty!(s.waves)
    return nothing
end

# Compute only the transitive predecessors of a new inductive group.
# Its own family, constructor and recursor names are scoped by checkgroup!.
function grouppremises!(s, e, data)
    prepareheights!(s, e)
    for field in ("types", "ctors", "recs"), item in data[field]
        if haskey(s.pending, name(e, item["name"]))
            reject("duplicate declaration")
        end
        termheight!(s, e, term(e, item["type"]))
    end
    for recursor in data["recs"], rule in recursor["rules"]
        termheight!(s, e, term(e, rule["rhs"]))
    end
    return s.strings ? drainmatrix!(s, e) : checkslice!(s, e)
end

function planpending!(s, e)
    prepareheights!(s, e)
    for d in s.jobs
        producerheight!(s, e, d.name)
    end
    return nothing
end

function drainmatrix!(s, e)
    planpending!(s, e)
    checkslice!(s, e)
    empty!(s.jobs)
    empty!(s.ranks)
    return nothing
end
# At EOF each pending declaration is owned by its wave. There is no next
# input record that could consult the importer or the dependency workspace.
function finishpending!(s::MatrixStream, e)
    planpending!(s, e)
    s.heights = Int32[]
    s.touched = Int32[]
    s.jobs = MatrixDecl[]
    s.ranks = Int[]
    s.pending = NameTable{Int}()
    s.visible = BitSet()
    if length(e.nodes) >= 1 << 20
        GC.gc()
    end
    return checkslice!(s, e)
end

# Registration can affect implicit computation and makes demands of its own
# on the current environment. Keep the original boundary for those effects.
function registersoperation(e, kind, id)
    path = primitivepath(e, id)
    if !isnothing(path) && haskey(primitive_operations, path)
        return true
    end
    if kind == "def" && !iszero(e.nat[1]) && e.parts.parents[id] == e.nat[1]
        return last(e.parts[id]) in NAT_LABELS
    end
    return false
end

function queueconstant!(s, e, kind, data)
    id = freshname(e, data)
    if haskey(s.pending, id)
        reject("duplicate or anonymous declaration")
    end
    entercheckedparams!(e, data)
    params = e.paramsid
    ty = term(e, decltype(data))
    body = kind == "axiom" ? Int32(0) : term(e, declvalue(data))
    d = MatrixDecl(id, params, ty, body, kind, data, s.line, registersoperation(e, kind, id))
    visibleterm!(s, e, ty)
    visibleterm!(s, e, body)
    return stagejob!(s, e, d)
end

function stagejob!(s, e, d)
    if d.registers
        drainmatrix!(s, e)
    end
    push!(s.jobs, d)
    push!(s.ranks, 0)
    s.pending[d.name] = length(s.jobs)
    if d.registers
        drainmatrix!(s, e)
    end
    return nothing
end

function (s::MatrixStream)(e, kind, data)
    if kind in ("axiom", "def", "thm", "opaque") && !unsafedecl(kind, data)
        queueconstant!(s, e, kind, data)
    else
        if kind == "inductive"
            grouppremises!(s, e, data)
        else
            drainmatrix!(s, e)
        end
        checkgroup!(e, kind, data)
        s.special += 1
    end
    s.groups += 1
    return nothing
end
