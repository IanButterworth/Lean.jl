# Lean's C ABI, initializer semantics and frontend snapshots are version specific.
const FRONTEND_REVISION = "611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9"
const BRIDGE_DIR = joinpath(@__DIR__, "..", "native")
const FRONTEND_LOCK = ReentrantLock()

function toolchain(p::Project)
    if !Sys.islinux() || Sys.WORD_SIZE != 64
        error("the embedded Lean frontend requires 64-bit Linux")
    end
    paths = readlines(lakecmd(p, "env", "printenv", "LEAN_SYSROOT", "LEAN_PATH"))
    if length(paths) != 2
        error("Lake did not provide LEAN_SYSROOT and LEAN_PATH")
    end
    root = realpath(first(paths))
    lean = joinpath(root, "bin", "lean")
    if readchomp(`$lean --githash`) != FRONTEND_REVISION
        error("the embedded frontend requires the official Lean 4.36.0 toolchain")
    end
    paths = map(d -> abspath(p.dir, d), split(last(paths), ':'))
    return root, join(paths, ':')
end

function compilebridge(dir, root)
    lean = joinpath(root, "bin", "lean")
    lib = joinpath(root, "lib", "lean")
    inc = joinpath(root, "include")
    code = joinpath(dir, "JuliaLean.c")
    output = joinpath(dir, "libJuliaLean.so")
    cmd = Cmd(`$lean -c $code JuliaLean.lean`; dir = BRIDGE_DIR)
    run(addenv(cmd, "LEAN_PATH" => nothing, "LEAN_SYSROOT" => root))
    shim = joinpath(BRIDGE_DIR, "bridge.c")
    run(`cc -O2 -fPIC -shared -pthread -I$inc -o $output $code $shim
        -L$lib -lLeanExport -lleanshared -Wl,-rpath,$lib -Wl,-z,defs`)
    return output
end

# Compile once per toolchain and source revision. Publish only a complete .so.
function bridgepath(root)
    inputs = (
        root, FRONTEND_REVISION, Sys.MACHINE, read(joinpath(BRIDGE_DIR, "JuliaLean.lean"), String),
        read(joinpath(BRIDGE_DIR, "bridge.c"), String),
    )
    key = bytes2hex(sha256(join(inputs, '\0')))
    dir = joinpath(first(DEPOT_PATH), "scratchspaces", string(Base.PkgId(Lean).uuid), "frontend")
    path = joinpath(dir, "$key.so")
    if !isfile(path)
        mkpath(dir)
        mktempdir(dir) do temp
            Base.Filesystem.rename(compilebridge(temp, root), path)
        end
    end
    return path
end

function loadbridge(root)
    if any(p -> basename(p) == "libleanshared.so", Libdl.dllist())
        error("a Lean runtime is already loaded, start a fresh Julia process")
    end
    # Lean's interpreter resolves native declarations by symbol. Keep the
    # library and its worker alive until the process exits.
    lib = Libdl.dlopen(bridgepath(root), Libdl.RTLD_NOW | Libdl.RTLD_GLOBAL)
    return Libdl.dlsym(lib, :jllean_call)
end

struct NativeReply
    state::Ptr{Cvoid}
    data::Ptr{UInt8}
    size::Csize_t
end

# The worker owns all Lean objects. This handle owns exactly one reference.
mutable struct NativeHandle
    const call::Ptr{Cvoid}
    const state::Ptr{Cvoid}
    function NativeHandle(call, state)
        if state == C_NULL
            error("the Lean frontend did not return an environment")
        end
        return finalizer(releasehandle, new(call, state))
    end
end

Base.deepcopy_internal(h::NativeHandle, ::IdDict) = h

function releasehandle(h::NativeHandle)
    fn = h.call
    @ccall $fn(
        C_NULL::Cstring, h.state::Ptr{Cvoid}, C_NULL::Ptr{Cvoid}, C_NULL::Cstring,
        C_NULL::Cstring, C_NULL::Ptr{NativeReply}
    )::Cint
    return nothing
end

"""An error reported by the embedded Lean frontend, including its diagnostics."""
struct ElaborationError <: Exception
    message::String
end

Base.showerror(io::IO, e::ElaborationError) = print(io, e.message)

handleptr(::Nothing) = C_NULL
handleptr(h::NativeHandle) = h.state

function nativecall(fn, op, base, old, arg::AbstractString, source::AbstractString)
    if fn == C_NULL
        throw(ArgumentError("native environments cannot be transferred across Julia processes"))
    end
    answer = Ref{NativeReply}()
    status = GC.@preserve base old begin
        @ccall $fn(
            op::Cstring, handleptr(base)::Ptr{Cvoid}, handleptr(old)::Ptr{Cvoid},
            arg::Cstring, source::Cstring, answer::Ref{NativeReply}
        )::Cint
    end
    return unpackreply(status, answer)
end

# An owned output buffer lets the NDJSON reader consume the export without a string copy.
function unpackreply(status, answer)
    if status < 0
        error("Lean runtime initialization or request failed")
    end
    reply = answer[]
    bytes = unsafe_wrap(Vector{UInt8}, reply.data, Int(reply.size); own = true)
    if status != 0
        throw(ElaborationError(String(bytes)))
    end
    return reply.state, bytes
end
