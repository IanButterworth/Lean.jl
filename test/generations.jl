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
