using Lean
include(joinpath(@__DIR__, "..", "test", "ndjson_fixtures.jl"))

# A conversion-heavy family. For every distinct a : D, check that a proof
# of P ((twice^k s) a) also proves P ((twice^(k-1) (λ x => s (s x))) a).
function conversionfamily!(x, k)
    D, s, p, h = (name!(x, label) for label in ("D", "s", "P", "h"))
    axiom!(x, D, esort!(x, lsucc!(x, 0)))
    d = econst!(x, D)
    arrow = epi!(x, d, d)
    axiom!(x, s, arrow)
    axiom!(x, p, epi!(x, d, esort!(x, 0)))
    f, var = ebvar!(x, 1), ebvar!(x, 0)
    family, step = econst!(x, p), econst!(x, s)
    axiom!(x, h, epi!(x, d, eapp!(x, family, var)))
    twice = elam!(x, arrow, elam!(x, d, eapp!(x, f, eapp!(x, f, var))))
    left = eapp!(x, twice, step)
    right = elam!(x, d, eapp!(x, step, eapp!(x, step, var)))
    for _ in 2:k
        left, right = eapp!(x, twice, left), eapp!(x, twice, right)
    end
    return (; d, family, proof = econst!(x, h), left, right)
end

function conversionworkload(n, k)
    x = Export()
    family = conversionfamily!(x, k)
    names = [name!(x, "a$i") for i in 1:n]
    for a in names
        axiom!(x, a, family.d)
    end
    for (i, a) in enumerate(names)
        c = econst!(x, a)
        ty = eapp!(x, family.family, eapp!(x, family.right, c))
        pf = eapp!(x, family.proof, eapp!(x, family.left, c))
        thm!(x, name!(x, "example$i"), ty, pf)
    end
    return exporttext(x)
end

function measurematrix(source, samples)
    baseline = Lean.check(source)
    result = Lean.matrixcheck(source)
    @assert result.groups == baseline
    println(result)
    scalar, matrix = Float64[], Float64[]
    for i in 1:samples
        order = ((Lean.check, scalar), (Lean.matrixcheck, matrix))
        for (f, times) in (isodd(i) ? order : reverse(order))
            GC.gc()
            push!(times, @elapsed f(source))
        end
    end
    a, b = sort!(scalar)[cld(samples, 2)], sort!(matrix)[cld(samples, 2)]
    println("median (s)  check=", a, "  matrixcheck=", b, "  speedup=", round(a / b; digits = 3))
    return nothing
end

function matrixbench(paths)
    println("Julia ", VERSION, "  threads=", Threads.nthreads(:default))
    if isempty(paths)
        mktemp() do path, io
            write(io, conversionworkload(96, 10))
            close(io)
            measurematrix(path, 5)
        end
    end
    for path in paths
        println(path)
        measurematrix(path, 3)
    end
    return nothing
end

if abspath(PROGRAM_FILE) == @__FILE__
    matrixbench(ARGS)
end
