# Check a clean library graph, including a transitive meta dependency.
using Lean, Test

const CONFIG = """
name = "sample"
defaultTargets = ["Lib", "hello"]
[[lean_lib]]
name = "Lib"
[[lean_exe]]
name = "hello"
root = "Main"
"""

function writelibrary(dir)
    write(joinpath(dir, "lakefile.toml"), CONFIG)
    lib = mkdir(joinpath(dir, "Lib"))
    write(joinpath(lib, "Value.lean"), "module\npublic def value : Nat := 42\n")
    write(joinpath(lib, "Tool.lean"), "module\npublic import Lib.Value\npublic def tool := value\n")
    write(joinpath(lib, "Pure.lean"), "module\npublic abbrev pureValue : Nat := 123\n")
    write(joinpath(dir, "Main.lean"), "def main : IO Unit := IO.println 42\n")
    return write(
        joinpath(dir, "Lib.lean"), """
        module
        public import Lib.Pure
        public import Lib.Value
        meta import Lib.Tool
        #eval tool
        example : pureValue = 123 := by rfl
        """
    )
end

function verifyoutputs(dir)
    build = joinpath(dir, ".lake", "build")
    ir = joinpath(build, "ir")
    for name in ["Lib", "Lib/Pure", "Lib/Tool", "Lib/Value"]
        @test isfile(joinpath(build, "lib", "lean", name * ".olean"))
    end
    @test isfile(joinpath(ir, "Lib", "Value.c"))
    @test isfile(joinpath(ir, "Lib", "Tool.c"))
    @test !isfile(joinpath(ir, "Lib", "Pure.c"))
    @test !isfile(joinpath(ir, "Lib.c"))
    @test !isfile(joinpath(build, "bin", "hello"))
    return
end

function verifyfailures(p)
    for target in ["Missing", "hello"]
        @test_throws ProcessFailedException Lean.build(p, target; check_only = true, stdout = devnull, stderr = devnull)
    end
    source = joinpath(p.dir, "Lib", "Pure.lean")
    valid = read(source, String)
    write(source, valid * "theorem bad : False := by trivial\n")
    @test_throws ProcessFailedException Lean.build(p, "Lib"; check_only = true, stdout = devnull, stderr = devnull)
    write(source, valid)
    @test Lean.build(p, "Lib") === p
    @test isfile(joinpath(p.dir, ".lake", "build", "ir", "Lib", "Pure.c"))
    return
end

@testset "Fresh library build" begin
    mktempdir() do tmp
        dir = mkdir(joinpath(tmp, "New library α"))
        writelibrary(dir)
        config = joinpath(dir, "lakefile.toml")
        original = read(config)
        p = Lean.build(; dir, check_only = true)
        @test read(config) == original
        verifyoutputs(dir)
        verifyfailures(p)
    end
end

@testset "Legacy library and Lean DSL" begin
    mktempdir() do dir
        write(joinpath(dir, "lakefile.lean"), "import Lake\nopen Lake DSL\npackage sample\nlean_lib Lib\n")
        write(joinpath(dir, "Lib.lean"), "def answer := 42\n")
        @test_throws ProcessFailedException Lean.build(; dir, check_only = true, stdout = devnull, stderr = devnull)
        p = Lean.build("Lib"; dir, check_only = true)
        @test isfile(joinpath(p.dir, ".lake", "build", "lib", "lean", "Lib.olean"))
    end
end
