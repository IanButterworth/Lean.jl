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

function publish!(e, d)
    e.paramsid = d.params
    e.params = e.parameterlistsbyid[d.params]
    body = d.kind == "def" ? d.body : Int32(0)
    e.declarations[d.name] = Declaration(d.params, d.ty, body, hintheight(d.data))
    if d.registers && d.kind == "def"
        e.fuel, e.depth, e.alpha = ALPHA_ADAPTIVE_STEPS, 0, false
        e.itehead = 0
        certifyop!(e, d.name)
    end
    return matchprimitive!(e, d.kind, d.data, d.name)
end

function commitbatch!(s, e, wave)
    for d in wave
        try
            publish!(e, d)
        catch err
            matrixerror(err, d.line)
        end
        if d.name <= length(s.pending.slots)
            s.pending.slots[d.name] = nothing
        end
    end
    return nothing
end

# A worker owns a private semantic store for the whole slice. No new input
# is parsed while workers exist, so all imported universe IDs remain stable.
const MATRIX_GRAIN = 16
function matrixlanes(width)
    return min(Threads.nthreads(:default), cld(width, MATRIX_GRAIN))
end

# A lane starts with its own tile and claims subsequent tiles as it
# finishes. Each result has one writer, independent of task migration.
struct MatrixQueue{R}
    jobs::Vector{MatrixDecl}
    tile::Int
    next::Threads.Atomic{Int}
    results::Vector{R}
end
function MatrixQueue(wave, lanes, results)
    tile = min(4 * MATRIX_GRAIN, cld(length(wave), lanes))
    n = cld(length(wave), tile)
    return MatrixQueue(wave, tile, Threads.Atomic{Int}(lanes + 1), similar(results, n))
end

function processlane!(queue, e, cache, i)
    try
        while i <= length(queue.results)
            lo = (i - 1) * queue.tile + 1
            hi = min(i * queue.tile, length(queue.jobs))
            queue.results[i] = solveblock!(e, queue.jobs[lo:hi], cache)
            i = Threads.atomic_add!(queue.next, 1)
        end
    catch err
        return err
    end
    return nothing
end

# All tasks join before publishing a wave or propagating any failure.
function runwave!(s, workers, caches, wave, lanes)
    queue = MatrixQueue(wave, lanes, s.results)
    tasks = Task[]
    @sync for i in 1:lanes
        task = Threads.@spawn onlargestack(() -> processlane!(queue, workers[i], caches[i], i))
        push!(tasks, task)
    end
    for task in tasks
        err = fetch(task)
        if !isnothing(err)
            throw(err)
        end
    end
    append!(s.results, queue.results)
    return nothing
end

function serialwave!(s, e, wave)
    tile = 4 * MATRIX_GRAIN
    for first in 1:tile:length(wave)
        last = min(first + tile - 1, length(wave))
        chunk = length(wave) <= tile ? wave : wave[first:last]
        push!(s.results, solveblock!(e, chunk, s.cache))
    end
    return nothing
end

function checkslice!(s, e)
    if isempty(s.waves)
        return finishslice!(s)
    end
    count = matrixlanes(maximum(length, s.waves))
    workers = [i == 1 ? e : matrixworker(e) for i in 1:count]
    caches = [i == 1 ? s.cache : lanecache(s.cache) for i in 1:count]
    s.lanes = max(s.lanes, count)
    for wave in s.waves
        checkwave!(s, workers, caches, wave)
    end
    return finishslice!(s)
end

function checkwave!(s, workers, caches, wave)
    push!(s.sizes, length(wave))
    lanes = matrixlanes(length(wave))
    if lanes == 1
        serialwave!(s, first(workers), wave)
    else
        runwave!(s, workers, caches, wave, lanes)
        s.parallel += length(wave)
    end
    return commitbatch!(s, first(workers), wave)
end

function matrixsummary(s)
    batches = length(s.sizes)
    return (;
        groups = s.groups, barriers = s.special, batches, lanes = s.lanes,
        peak = maximum(s.sizes; init = 0), parallel = s.parallel,
        mean = iszero(batches) ? 0.0 : sum(s.sizes) / batches,
        blocksummary(s.results)...,
    )
end

function blocksummary(results::Vector{MatrixResult})
    return (;
        judgments = sum(r -> r.judgments, results; init = 0),
        substitutions = sum(r -> r.substitutions, results; init = 0),
        height = maximum(r -> r.layers, results; init = 0),
        width = maximum(r -> r.width, results; init = 0),
    )
end

function matrixstream(io, stream)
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
    return onlargestack(() -> matrixstream(io, MatrixStream()))
end
function matrixcheck(path::AbstractString)
    return open(matrixcheck, path)
end

# Diagnostic form with every non-seed inference row materialized for cost analysis.
function matrixtrace(io::IO)
    stream = MatrixStream(; cache = ClosedColumns(), results = MatrixResult[])
    return onlargestack(() -> matrixstream(io, stream))
end
function matrixtrace(path::AbstractString)
    return open(matrixtrace, path)
end
