# Split only independent columns. No store handle, mutable interning table
# or reduction cache crosses a worker boundary. Syntax and checked declarations
# stay read-only until all workers have joined.
function matrixworker(e::ExportEnv)
    return ExportEnv(;
        facts = e.facts, nodes = e.nodes, parts = e.parts, literals = e.literals,
        universes = deepcopy(e.universes), arguments = copy(e.arguments), argids = deepcopy(e.argids),
        parameterlistsbyid = e.parameterlistsbyid, declarations = e.declarations, unsafenames = e.unsafenames,
        recursors = e.recursors, structures = e.structures, families = e.families, constructors = e.constructors,
        nat = e.nat, bools = e.bools, ite = e.ite, quot = e.quot,
        quotmk = e.quotmk, quotlift = e.quotlift, quotind = e.quotind,
        native = e.native, intnative = e.intnative, intctors = e.intctors,
        store = Store(1 << 12), tables = scratchtables(),
    )
end

# Errors are collected after the barrier. A failed worker must never leave
# another one running while the caller resumes parsing or discards the input.
function tryblock(e, decls)
    try
        return solveblock!(e, decls)
    catch err
        return err
    end
end
function threadedblocks(e, decls, lanes)
    workers = [i == 1 ? e : matrixworker(e) for i in 1:lanes]
    chunks = [decls[i:lanes:end] for i in 1:lanes]
    tasks = Task[]
    @sync for i in 1:lanes
        task = Threads.@spawn onlargestack(() -> tryblock(workers[i], chunks[i]))
        push!(tasks, task)
    end
    results = MatrixResult[]
    for task in tasks
        result = fetch(task)
        if !(result isa MatrixResult)
            throw(result)
        end
        push!(results, result)
    end
    return results
end

Base.@kwdef mutable struct MatrixStream
    const pending::Vector{MatrixDecl} = MatrixDecl[]
    const names::Set{Int32} = Set{Int32}()
    const resolved::BitSet = BitSet()
    const cache::ClosedColumns = ClosedColumns()
    const results::Vector{MatrixResult} = MatrixResult[]
    line::Int = 0
    groups::Int = 0
    special::Int = 0
    batches::Int = 0
    lanes::Int = 0
end
finishpending!(s::MatrixStream, e) = drainmatrix!(s, e)
function recordline!(stream::MatrixStream, line)
    return stream.line = line
end

# Only successful lookups are monotone across batches. String literals
# have implicit dependencies on earlier primitives, so they force a barrier.
function resolvedterm!(stream, e, id)::Bool
    if id == 0 || id in stream.resolved
        return true
    end
    n = e.nodes[id]
    if n.tag == StrLit || (n.tag == ConstTerm && !haskey(e.declarations, n.a))
        return false
    end
    for (child, _) in alpha_children(n)
        if !resolvedterm!(stream, e, child)
            return false
        end
    end
    push!(stream.resolved, id)
    return true
end

function publish!(e, d)
    e.paramsid = d.params
    e.params = e.parameterlistsbyid[d.params]
    body = d.kind == "def" ? d.body : Int32(0)
    e.declarations[d.name] = Declaration(d.params, d.ty, body, hintheight(d.data))
    if d.kind == "def"
        e.fuel, e.depth, e.alpha = ALPHA_ADAPTIVE_STEPS, 0, false
        e.itehead = 0
        certifyop!(e, d.name)
    end
    return matchprimitive!(e, d.kind, d.data, d.name)
end

function commitbatch!(stream, e)
    for d in stream.pending
        try
            publish!(e, d)
        catch err
            matrixerror(err, d.line)
        end
    end
    empty!(stream.pending)
    empty!(stream.names)
    return nothing
end

# Amortize the private kernel workspace over several columns per lane.
const MATRIX_GRAIN = 16
function drainmatrix!(stream, e)
    decls = stream.pending
    if isempty(decls)
        return
    end
    lanes = min(Threads.nthreads(:default), cld(length(decls), MATRIX_GRAIN))
    if lanes == 1
        push!(stream.results, solveblock!(e, decls, stream.cache))
    else
        append!(stream.results, threadedblocks(e, decls, lanes))
    end
    stream.lanes = max(stream.lanes, lanes)
    stream.batches += 1
    return commitbatch!(stream, e)
end

# Resolve external IDs at the actual record, before any future syntax is
# imported. Never make the names of the pending batch visible to a worker.
function queueconstant!(stream, e, kind, data)
    id = freshname(e, data)
    if id in stream.names
        reject("duplicate or anonymous declaration")
    end
    entercheckedparams!(e, data)
    params = e.paramsid
    ty = term(e, decltype(data))
    body = kind == "axiom" ? Int32(0) : term(e, declvalue(data))
    if !resolvedterm!(stream, e, ty) || !resolvedterm!(stream, e, body)
        drainmatrix!(stream, e)
    end
    push!(stream.names, id)
    push!(stream.pending, MatrixDecl(id, params, ty, body, kind, data, stream.line))
    return nothing
end

function (stream::MatrixStream)(e, kind, data)
    if kind in ("axiom", "def", "thm", "opaque") && !unsafedecl(kind, data)
        queueconstant!(stream, e, kind, data)
    else
        drainmatrix!(stream, e)
        checkgroup!(e, kind, data)
        stream.special += 1
    end
    stream.groups += 1
    return nothing
end

function matrixsummary(s)
    return (;
        groups = s.groups, barriers = s.special, batches = s.batches, lanes = s.lanes,
        judgments = sum(r -> r.judgments, s.results; init = 0),
        substitutions = sum(r -> r.substitutions, s.results; init = 0),
        height = maximum(r -> r.layers, s.results; init = 0),
        width = maximum(r -> r.width, s.results; init = 0),
    )
end

function matrixstream(io)
    stream = MatrixStream()
    try
        readexport(stream, io)
    catch err
        if err isa MatrixFailure
            throw(err.cause)
        end
        rethrow()
    end
    return matrixsummary(stream)
end

"""
    Lean.matrixcheck(io::IO)
    Lean.matrixcheck(path::AbstractString)

Check an NDJSON export by batched sparse inference. Return a named tuple
with the group count and pipeline statistics. Failures throw `Verdict`.
A supplied stream is left open. This experimental API uses the default
Julia thread pool and does not change the behavior of `Lean.check`.
"""
function matrixcheck(io::IO)
    return onlargestack(() -> matrixstream(io))
end
function matrixcheck(path::AbstractString)
    return open(matrixcheck, path)
end
