function matrixoutcome(source)
    try
        return (0, Lean.matrixcheck(IOBuffer(source)).groups)
    catch err
        if !(err isa Verdict)
            rethrow()
        end
        return (err.code, 0)
    end
end

function referenceoutcome(source)
    try
        return (0, Lean.check(IOBuffer(source)))
    catch err
        if !(err isa Verdict)
            rethrow()
        end
        return (err.code, 0)
    end
end

@testset "matrix verdicts and counts" begin
    for file in readdir(joinpath(@__DIR__, "fixtures"); join = true)
        if endswith(file, ".ndjson")
            bytes = read(file)
            @test matrixoutcome(bytes) == referenceoutcome(bytes)
        end
    end
    io = IOBuffer(HEADER)
    @test Lean.matrixcheck(io).groups == 0
    @test (isopen(io) && eof(io))
    @test matrixoutcome("") == (1, 0)
    @test matrixoutcome(replace(HEADER, "3.1.0" => "4.0.0")) == (2, 0)
end

# Compare all three sparse projections against explicit 0/1 matrices,
# including permutation and repeated columns.
@testset "premise matrices" begin
    cols = [1 3 2; 2 1 2; 1 3 3]
    rows = [3, 1, 2, 3]
    x = [13, 17, 19]
    result = zeros(Int, 3, length(rows))
    K.project!(result, K.PremiseMap(cols), rows, x)
    for k in 1:3
        m = [Int(cols[k, r] == j) for r in rows, j in eachindex(x)]
        @test result[k, :] == m * x
    end
    @test K.premiseproduct(K.MAX_WORK, K.MAX_WORK, UInt64(1)) == K.MAX_WORK
    @test K.premiseproduct(K.NO_DERIVATION, UInt64(0), UInt64(0)) == K.NO_DERIVATION
end

# CIC II, §6. Reuse exactly the same syntax ID at each shared occurrence.
function dependentfamily!(x)
    D, z, b, P, f, g = (name!(x, label) for label in ("D", "z", "b", "P", "f", "g"))
    axiom!(x, D, esort!(x, lsucc!(x, 0)))
    d = econst!(x, D)
    axiom!(x, z, d)
    axiom!(x, b, epi!(x, d, epi!(x, d, d)))
    axiom!(x, P, epi!(x, d, esort!(x, 0)))
    var = ebvar!(x, 0)
    pv = eapp!(x, econst!(x, P), var)
    axiom!(x, f, epi!(x, d, pv))
    axiom!(x, g, epi!(x, d, epi!(x, pv, d)))
    return (; d, z = econst!(x, z), b = econst!(x, b), f = econst!(x, f), g = econst!(x, g), var)
end

function dependentexample(n, mode)
    x = Export()
    a = dependentfamily!(x)
    delta = elam!(x, a.d, eapp!(x, a.b, a.var, a.var))
    t = u = a.z
    for _ in 1:n
        t = eapp!(x, delta, t)
        u = eapp!(x, a.b, u, u)
    end
    left = mode == :redex ? t : u
    right = mode == :normal ? u : mode == :wrong ? a.z : t
    root = eapp!(x, a.g, left, eapp!(x, a.f, right))
    def!(x, name!(x, "result"), a.d, root)
    return exporttext(x), root
end

# Isolate the expression judgment so that the outer declaration's type
# contributes neither an extra leaf nor an extra root.
function derivationcost(source, root)
    e = K.readexport(K.checkgroup!, IOBuffer(source))
    id = K.term(e, root)
    d = K.MatrixDecl(0, 1, id, 0, "axiom", K.NO_CONSTANT, 0, false)
    plan = K.ruleplan(e, [d])
    K.startdeclaration!(e)
    table, _ = K.solvelayers!(e, K.MatrixState([d]), plan)
    tree = table[only(plan.roots)[1]].cost
    dag = count(r -> !r.extend, plan.rules) - 1
    return tree, dag
end

@testset "dependent substitution, conversion and sharing" begin
    for n in (2, 5, 9)
        t = dependentexample(n, :redex)
        u = dependentexample(n, :normal)
        @test derivationcost(t...) == (16n + 7, n + 12)
        @test derivationcost(u...) == (8 * 2^n - 1, 2n + 7)
        for mode in (:redex, :normal, :conversion, :wrong)
            source, _ = dependentexample(n, mode)
            expected = mode == :wrong ? (1, 0) : (0, 7)
            @test matrixoutcome(source) == referenceoutcome(source) == expected
        end
    end
end

function matrixcolumns(bad = 0)
    x = Export()
    u = name!(x, "u")
    ty = esort!(x, lparam!(x, u))
    for i in 1:96
        a = ebvar!(x, 0)
        t = epi!(x, ty, epi!(x, a, ebvar!(x, 1)))
        v = elam!(x, ty, elam!(x, a, a))
        params = i == bad ? Int[] : [u]
        def!(x, name!(x, "id$i"), t, v; params)
    end
    return exporttext(x)
end

@testset "parallel columns, private levels and deterministic barriers" begin
    source = matrixcolumns()
    result = Lean.matrixcheck(IOBuffer(source))
    @test result.groups == Lean.check(IOBuffer(source)) == 96
    @test result.batches == 1
    @test result.lanes == min(Threads.nthreads(:default), cld(96, K.MATRIX_GRAIN))
    @test result.width > 1
    @test matrixoutcome(matrixcolumns(42)) == (1, 0)
    x = Export()
    p, q = name!(x, "p"), name!(x, "q")
    axiom!(x, p, econst!(x, q))
    axiom!(x, q, esort!(x, 0))
    @test matrixoutcome(exporttext(x)) == (1, 0)
end

@testset "wide sparse products and reused value handles" begin
    n = 2 * K.MATRIX_TILE + 17
    rows = collect(1:n)
    p = K.PremiseMap(repeat(reshape([1, 2, 2], 3, 1), 1, n))
    rules = [K.RuleRow(i, 1, 0, isodd(i)) for i in rows]
    plan = K.RulePlan(rules, p, [rows], [(1, 2)], Tuple{Int, K.Judgment}[])
    layer = K.MatrixLayer(n)
    v = K.Judgment(K.Value(42), K.EMPTY, 7)
    table = [K.UNIT_JUDGMENT, v]
    K.liftlayer!(layer, plan, rows, table)
    @test layer.costs == [14 + iseven(i) for i in rows]
    table[1] = K.FAILED_JUDGMENT
    K.liftlayer!(layer, plan, rows, table)
    @test all(==(K.NO_DERIVATION), layer.costs)
    cache = K.ClosedColumns()
    K.storecolumn!(cache, 7, 3, 1, v)
    @test K.seedcolumn(cache, 7, 3, 1) == v
    @test K.seedcolumn(cache, 7, 4, 1) == K.FAILED_JUDGMENT
    @test K.seedcolumn(cache, 7, 3, 2) == K.FAILED_JUDGMENT
end

@testset "checking before specialization and before publication" begin
    x = Export()
    one = lsucc!(x, 0)
    prop, ty, higher = esort!(x, 0), esort!(x, one), esort!(x, lsucc!(x, one))
    var = ebvar!(x, 0)
    body = eapp!(x, elam!(x, var, var), prop)
    value = eapp!(x, elam!(x, higher, body), ty)
    def!(x, name!(x, "unsound"), ty, value)
    @test matrixoutcome(exporttext(x)) == (1, 0)
    x = Export()
    a = name!(x, "a")
    prop, ty = esort!(x, 0), esort!(x, lsucc!(x, 0))
    def!(x, a, ty, elet!(x, prop, prop, ty))
    axiom!(x, name!(x, "b"), econst!(x, a))
    @test matrixoutcome(exporttext(x)) == (1, 0)
end

# The input is chain-major. With depth d and k chains, the first symbol
# of each chain can be checked in one common wave regardless of distance.
function separatedchains(k, depth; bad = 0)
    x = Export()
    ty = esort!(x, lsucc!(x, 0))
    for i in 1:k
        last = name!(x, "root$i")
        axiom!(x, last, ty)
        for j in 2:depth
            next = name!(x, "item$(i)_$j")
            value = (i == bad && j == 2) ? ty : econst!(x, last)
            def!(x, next, ty, value)
            last = next
        end
    end
    return exporttext(x)
end

function wavesizes(text)
    s = K.MatrixStream()
    K.onlargestack(() -> K.readexport(s, IOBuffer(text)))
    return s.sizes
end

@testset "noncontiguous dependencies and parallel publication" begin
    source = separatedchains(513, 5)
    @test wavesizes(source) == fill(513, 5)
    stats = K.matrixcheck(IOBuffer(source))
    @test stats.groups == 2565
    @test stats.batches == 5
    @test stats.peak == stats.mean == 513
    @test stats.parallel == (Threads.nthreads(:default) > 1 ? 2565 : 0)
    @test matrixoutcome(source) == referenceoutcome(source)
    wrong = separatedchains(513, 3; bad = 509)
    @test matrixoutcome(wrong) == referenceoutcome(wrong) == (1, 0)
    @test wavesizes(separatedchains(1, 1024)) == ones(Int, 1024)
end

# Only PredicateOn in indexed-alias is needed to install IsPoint.
# The two unrelated declarations straddle the inductive record.
function acrossinductive()
    rows = fixturelines("indexed-alias.ndjson")
    x = Export(rows[1:(end - 1)])
    axiom!(x, name!(x, "before"), 0)
    add!(x, last(rows))
    axiom!(x, name!(x, "after"), 0)
    return exporttext(x)
end

@testset "scheduling across inductive declarations" begin
    source = acrossinductive()
    @test matrixoutcome(source) == referenceoutcome(source) == (0, 4)
    @test wavesizes(source) == [1, 2]
    conflict = replace(source, "before" => "IsPoint")
    @test matrixoutcome(conflict) == referenceoutcome(conflict) == (1, 0)
    rows = fixturelines("indexed-alias.ndjson")
    x = Export(rows[1:(end - 1)])
    axiom!(x, name!(x, "forward"), econst!(x, 8))
    add!(x, last(rows))
    later = exporttext(x)
    @test matrixoutcome(later) == referenceoutcome(later) == (1, 0)
end

# Both type and body edges, including a let value, constrain a consumer.
@testset "longest prerequisite path, repeated dependencies and joins" begin
    x = Export()
    a, b, c, d, e = (name!(x, n) for n in ("A", "B", "C", "D", "E"))
    ty = esort!(x, lsucc!(x, 0))
    axiom!(x, a, ty)
    axiom!(x, b, econst!(x, a))
    def!(x, c, ty, econst!(x, a))
    def!(x, d, ty, econst!(x, c))
    value = elet!(x, econst!(x, d), econst!(x, b), econst!(x, b))
    def!(x, e, econst!(x, a), value)
    text = exporttext(x)
    @test matrixoutcome(text) == referenceoutcome(text) == (0, 5)
    @test wavesizes(text) == [1, 2, 1, 1]
end

@testset "secondary cache collisions and declaration visibility" begin
    cache = K.lanecolumns()
    v = K.Judgment(K.Value(17), K.EMPTY, 9)
    alias = cache.mask + 2
    K.storecolumn!(cache, 1, 1, 1, v)
    @test K.seedcolumn(cache, alias, 1, 1) == K.FAILED_JUDGMENT
    K.storecolumn!(cache, alias, 1, 1, v)
    @test K.seedcolumn(cache, 1, 1, 1) == K.FAILED_JUDGMENT
    @test K.seedcolumn(cache, alias, 1, 1) == v
    x = Export()
    a = name!(x, "recursive")
    def!(x, a, esort!(x, lsucc!(x, 0)), econst!(x, a))
    @test matrixoutcome(exporttext(x)) == referenceoutcome(exporttext(x)) == (1, 0)
end

# The bank key must include the universe scope. Theorem and body checks
# remain individual even when the whole tile shares one type column.
function sharedroots(bad)
    x = Export()
    u = name!(x, "u")
    prop = esort!(x, 0)
    ty = esort!(x, lsucc!(x, 0))
    univ = esort!(x, lparam!(x, u))
    for i in 1:96
        def!(x, name!(x, "root$i"), ty, (i == 73 && bad == :body) ? ty : prop)
    end
    if bad == :theorem
        thm!(x, name!(x, "wrong"), ty, prop)
    end
    axiom!(x, name!(x, "a"), univ; params = [u])
    axiom!(x, name!(x, "b"), univ; params = bad == :scope ? Int[] : [u])
    return exporttext(x)
end

@testset "fused type bank, per-column masks and diagnostics" begin
    text = sharedroots(:ok)
    roots = Lean.matrixcheck(IOBuffer(text))
    trace = Lean.matrixtrace(IOBuffer(text))
    @test roots.groups == trace.groups == Lean.check(IOBuffer(text)) == 98
    @test roots.batches == trace.batches == 1
    @test roots.sorts + roots.reused == roots.groups
    @test roots.bodies == 96
    @test roots.reused > 80
    @test trace.judgments > 0
    for bad in (:scope, :body, :theorem)
        text = sharedroots(bad)
        @test matrixoutcome(text) == referenceoutcome(text) == (1, 0)
    end
end

@testset "exact support across the direct mask boundary" begin
    facts = K.FactTable()
    for n in (0, 1, 12, 13, 64, 65, 100), dependent in (false, true)
        value = K.ExprFacts(n == 0 ? 0 : UInt64(1) << (n - 1), n, dependent)
        push!(facts, value)
        @test facts[length(facts)] == value
    end
end
