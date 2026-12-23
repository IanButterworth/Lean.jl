@testset "repeated declarations still validate their own metadata" begin
    x = Export()
    a, b, c = (name!(x, n) for n in ("a", "b", "c"))
    prop = esort!(x, 0)
    ty = esort!(x, lsucc!(x, 0))
    def!(x, a, ty, prop)
    def!(x, b, ty, prop)
    def!(x, c, ty, econst!(x, b))
    @test verdict(x) == 0
    def!(x, a, ty, prop)
    @test verdict(x) == 1

    x = Export()
    a, b = (name!(x, n) for n in ("a", "b"))
    prop = esort!(x, 0)
    ty = esort!(x, lsucc!(x, 0))
    def!(x, a, ty, prop)
    thm!(x, b, ty, prop)
    @test verdict(x) == 1
end

@testset "repeated bodies require the same universe parameters" begin
    x = Export()
    u, v, a, b = (name!(x, n) for n in ("u", "v", "a", "b"))
    level = lparam!(x, u)
    ty, body = esort!(x, lsucc!(x, level)), esort!(x, level)
    def!(x, a, ty, body; params = [u])
    @test verdict(x) == 0
    def!(x, b, ty, body; params = [v])
    @test verdict(x) == 1
end

@testset "scope eviction never aliases closed entries" begin
    e = K.ExportEnv()
    closed = K.ClosedKey(Int32(1), Int32(1))
    scoped = K.EnvKey(Int32(1), Int32(1), K.Env(1))
    other = K.EnvKey(Int32(1), Int32(1), K.Env(2))
    h = UInt64(0)
    for cache in (e.tables.evals, e.tables.checked, e.tables.inferred)
        K.memoput!(cache, closed, h, UInt32(3))
        K.memoput!(cache, scoped, h, UInt32(4))
        @test K.memoget(cache, closed, h) == 3
        @test K.memoget(cache, scoped, h) == 4
        @test K.memoget(cache, other, h) == 0
    end
    K.renewscoped!(e.tables)
    for cache in (e.tables.evals, e.tables.checked, e.tables.inferred)
        @test K.memoget(cache, closed, h) == 3
        @test K.memoget(cache, scoped, h) == 0
    end
    K.resetvalues!(e)
    @test K.memoget(e.tables.checked, closed, h) == 0
end

@testset "successful declaration checks survive handle recycling" begin
    x = Export()
    a, b = name!(x, "a"), name!(x, "b")
    prop = esort!(x, 0)
    ty = esort!(x, lsucc!(x, 0))
    def!(x, a, ty, prop)
    def!(x, b, ty, prop)
    costs = Int[]
    K.readexport(IOBuffer(exporttext(x))) do e, kind, data
        K.resetvalues!(e)
        K.checkdecl!(e, kind, data)
        push!(costs, K.ALPHA_ADAPTIVE_STEPS - e.fuel)
        return nothing
    end
    @test first(costs) > 0
    @test last(costs) == 0
end

@testset "scoped rotation at a declaration boundary" begin
    e = K.ExportEnv()
    key = K.EnvKey(Int32(1), Int32(1), K.Env(1))
    h = K.keyhash(key)
    K.memoput!(e.tables.checked, key, h, UInt32(4))
    e.nextscoped = 0
    K.startdeclaration!(e)
    @test K.memoget(e.tables.checked, key, h) == 0
    @test e.nextscoped == e.store.count + K.SCOPED_INTERVAL
end

@testset "colliding judgments remain available in one generation" begin
    cache = K.TermCache(8)
    a = K.EnvKey(Int32(1), Int32(1), K.Env(1))
    b = K.EnvKey(Int32(1), Int32(1), K.Env(2))
    h = UInt64(0)
    K.memoput!(cache, a, h, UInt32(3))
    K.memoput!(cache, b, h, UInt32(4))
    @test K.memoget(cache, a, h) == 3
    @test K.memoget(cache, b, h) == 4
end

@testset "packed conversion results keep both handles across growth" begin
    e = K.ExportEnv()
    t = Val(:failures)
    values = (K.NONE, K.Value(1), K.Value(typemax(Int32)))
    keys = [K.PairKey(a, b) for a in values for b in values]
    for (i, key) in enumerate(keys)
        @test K.getflag(e, t, key, K.scopehash(key)) == -1
        K.putflag!(e, t, key, K.scopehash(key), isodd(i))
    end
    K.growtable!(e, t)
    for (i, key) in enumerate(keys)
        @test K.getflag(e, t, key, K.scopehash(key)) == Int(isodd(i))
    end
    K.resetvalues!(e)
    @test all(key -> K.getflag(e, t, key, K.scopehash(key)) == -1, keys)
end

@testset "conversion locals are reused only for the same captures" begin
    e = skipenv()
    dom = K.mksort(e, K.ZERO)
    K.addnode!(e, 0, K.Node(K.Bound, 0))
    K.addnode!(e, 1, K.Node(K.Bound, 1))
    a = K.mkbinder(e, true, false, Int32(1), dom, K.EMPTY, K.IDSUB)
    ra = K.rec(e, a)
    x = K.binderfresh(e, ra, ra, dom)
    @test K.binderfresh(e, ra, ra, dom) == x
    @test x != K.binderlocal(e, dom)
    captured = K.pushenv(e, K.EMPTY, x)
    b = K.mkbinder(e, true, false, Int32(2), dom, captured, K.IDSUB)
    rb = K.rec(e, b)
    @test K.binderfresh(e, ra, rb, dom) != x
    @test !K.defeq(e, a, b)
    y = K.etalocal(e, a, b, dom)
    @test y != x
    @test y == K.etalocal(e, a, b, dom)
    @test y != K.etalocal(e, a, y, dom)
end

@testset "store renewal severs all semantic cache handles" begin
    e = K.ExportEnv()
    dom = K.mksort(e, K.ZERO)
    K.binderlocal(e, dom)
    @test length(e.tables.locals) > 0
    K.renewstore!(e)
    @test e.store.count == 2
    @test e.store.nargs == 0
    @test e.store.nenvs == 0
    @test length(e.tables.locals) == 0
    @test e.nextscoped == K.SCOPED_INTERVAL
end
