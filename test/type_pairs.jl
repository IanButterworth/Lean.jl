@testset "compiled type pairs replay the current captures" begin
    e = skipenv()
    node(n) = (K.addnode!(e, length(e.nodes), n); Int32(length(e.nodes)))
    prop = node(K.Node(K.SortTerm, K.ZERO))
    zero, one, two = (node(K.Node(K.Bound, i)) for i in 0:2)
    lhs = node(K.Node(K.Pi, prop, one))
    rhs = node(K.Node(K.Pi, prop, two))
    dom = K.mksort(e, K.ZERO)
    x, y = K.mkvar(e, 0, dom), K.mkvar(e, 0, dom)
    pending = K.PairScope(K.EMPTY, K.IDSUB, x)
    scope(v) = K.PairScope(K.pushenv(e, K.EMPTY, v), K.IDSUB, y)
    matches(v) = K.typepair(e, lhs, pending, rhs, scope(v), false)
    @test matches(x)
    @test !matches(y)
    @test any(ent -> ent.count == 1, e.typepairs.entries)
    @test matches(x)
    @test !matches(y)
    @test !matches(K.UNUSED)
    @test !K.typepair(e, zero, pending, one, scope(x), true)
    @test K.typepair(e, zero, pending, one, scope(x), false)
    @test !K.typepair(e, one, pending, one, pending, false)
end

@testset "universe substitution and bounded comparison" begin
    e = skipenv()
    node(n) = (K.addnode!(e, length(e.nodes), n); Int32(length(e.nodes)))
    param = K.universe!(e.universes, K.LParam, Int32(2))
    t = node(K.Node(K.SortTerm, param))
    a = K.PairScope(K.EMPTY, K.IDSUB)
    b = K.PairScope(K.EMPTY, Int32(2))
    for _ in 1:3
        @test K.typepair(e, t, a, t, a, false)
        @test !K.typepair(e, t, a, t, b, false)
    end
    deep = t
    for _ in 1:12
        deep = node(K.Node(K.Pi, deep, deep))
    end
    for _ in 1:3
        @test !K.typepair(e, deep, a, deep, a, false)
    end
end
