function checkgroup!(env, kind, data)
    if unsafedecl(kind, data)
        return deferunsafe!(env, data)
    end
    checkdecl!(env, kind, data)
    return matchprimitive!(env, kind, data)
end

function checkstream(io::IO)
    checked = Ref(0)
    progress = get(ENV, "LEAN_JL_PROGRESS", "") == "1"
    readexport(io) do env, kind, data
        checkgroup!(env, kind, data)
        checked[] += 1
        if progress && iszero(checked[] % 10000)
            checkprogress(env, checked[])
        end
        return checked[]
    end
    return checked[]
end

function checkprogress(e, groups)
    println(
        stderr, "groups=", groups, " nodes=", length(e.nodes), " retained=", retained(e),
        " live_bytes=", livebytes(e.store), " substitutions=", length(e.substs), " peak_bytes=", Sys.maxrss()
    )
    return flush(stderr)
end

"""
    check(io::IO) -> Int
    check(path::AbstractString) -> Int

Verify a Lean export in NDJSON format and return the number of declaration
groups checked. Each call starts with a fresh kernel environment. An input stream
is read from its current position and left open.

Invalid or unsupported exports throw a [`Verdict`](@ref).
"""
function check(io::IO)
    return onlargestack(() -> checkstream(io))
end

function check(path::AbstractString)
    return open(check, path)
end

function checkargs(args)
    return if isempty(args)
        check(stdin)
    elseif length(args) == 1
        check(only(args))
    else
        throw(ArgumentError("usage: check.jl [export.ndjson]"))
    end
end

# CLI exit codes distinguish rejected exports from unexpected internal errors.
function main(args)
    try
        checkargs(args)
        return 0
    catch err
        if err isa Verdict
            showerror(stderr, err)
            println(stderr)
            return err.code
        end
        Base.showerror(stderr, err, catch_backtrace())
        println(stderr)
        return 3
    end
end
