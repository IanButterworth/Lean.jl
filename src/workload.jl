# Ahead-of-time compilation. Checking the bundled exports while the package
# image is generated compiles the checker's methods into that image, so a
# checking process starts with native code instead of compiling on demand.

const WORKLOAD_DIR = joinpath(dirname(@__DIR__), "test", "fixtures")
const WORKLOAD = joinpath.(
    WORKLOAD_DIR,
    (
        "indexed-alias.ndjson",
        "integer-primitives.ndjson",
        "ite.ndjson",
        "list-rules.ndjson",
        "mutual-tree.ndjson",
        "nat-add-ble.ndjson",
        "param-tree.ndjson",
        "quot-lift-reduction.ndjson",
    ),
)
foreach(include_dependency, WORKLOAD)
include_dependency(joinpath(@__DIR__, "primitive_signatures.toml"))

function runworkload()
    for file in WORKLOAD
        if !(main([file]) == 0)
            error("precompile workload failed: $file")
        end
    end
    return
end
if ccall(:jl_generating_output, Cint, ()) == 1
    runworkload()
    # Compile uncommon call shapes that the small fixtures do not exercise.
    precompile(apply, (ExportEnv, Value, Tuple{Value, Value}))
    precompile(addname!, (ExportEnv, Int, Int, String))
    precompile(whnfloop, (ExportEnv, Value, Val{true}))
    precompile(digest, (Tuple{String, Tuple{String, String, String}},))
    for n in (2, 4)
        precompile(append!, (Vector{BranchFact}, NTuple{n, BranchFact}))
    end
end
