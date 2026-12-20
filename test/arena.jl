# Run the unpacked public Lean Kernel Arena suite. A decline is a failed test.
using Lean, Test

function arenaverdict(path)
    try
        Lean.check(path)
        return 0
    catch err
        if !(err isa Lean.Verdict)
            rethrow()
        end
        return err.code
    end
end

function checkarena(root, kind, expected)
    count = 0
    for (dir, _, files) in walkdir(joinpath(root, kind)), file in files
        if endswith(file, ".ndjson")
            path = joinpath(dir, file)
            actual = arenaverdict(path)
            println(actual, " ", path)
            flush(stdout)
            @test actual == expected
            count += 1
            GC.gc()
        end
    end
    return @test count > 0
end

@testset "Lean Kernel Arena" begin
    checkarena(only(ARGS), "bad", 1)
    checkarena(only(ARGS), "good", 0)
end
