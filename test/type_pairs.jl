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
    K.enterparams!(e, Int32[2])
    levels = K.levelsid(e, Int32[K.ZERO])
    b = K.PairScope(K.EMPTY, K.substitution(e, e.paramsid, levels))
    zero = node(K.Node(K.SortTerm, K.ZERO))
    for _ in 1:3
        @test K.typepair(e, t, a, t, a, false)
        @test !K.typepair(e, t, a, t, b, false)
        @test K.typepair(e, t, b, zero, a, false)
        @test !K.typepair(e, t, a, zero, a, false)
    end
    deep = t
    for _ in 1:12
        deep = node(K.Node(K.Pi, deep, deep))
    end
    for _ in 1:3
        @test !K.typepair(e, deep, a, deep, a, false)
    end
end

@testset "dependent applications keep a pending slot until conversion" begin
    e = skipenv()
    prop = addnode!(e, K.SortTerm, K.ZERO)
    var = addnode!(e, K.Bound, 0)
    c, f = Int32(2), Int32(3)
    family = addnode!(e, K.ConstTerm, c, 1)
    fn = addnode!(e, K.ConstTerm, f, 1)
    codomain = addnode!(e, K.App, family, var)
    app = addnode!(e, K.App, fn, var)
    e.declarations[c] = K.Declaration(e.paramsid, addnode!(e, K.Pi, prop, prop), 0)
    e.declarations[f] = K.Declaration(e.paramsid, addnode!(e, K.Pi, prop, codomain), 0)
    dom = K.mksort(e, K.ZERO)
    x, y = K.mkvar(e, 0, dom), K.mkvar(e, 0, dom)
    left, right = K.pushenv(e, K.EMPTY, x), K.pushenv(e, K.EMPTY, y)
    inferapp(env) = K.closuretype(e, app, env, K.IDSUB, true)
    want = K.syntaxtype(e, codomain, left, K.IDSUB)
    for _ in 1:3
        t = inferapp(left)
        @test (t.id == codomain && t.env == K.EMPTY && t.value == x)
        @test K.convertclosures(e, t, want)
        @test !K.convertclosures(e, inferapp(right), want)
        @test K.defeq(e, K.materialize(e, t), K.materialize(e, want))
    end
    bad = addnode!(e, K.App, fn, prop)
    K.closuretype(e, bad, K.EMPTY, K.IDSUB, false)
    @test_throws K.Verdict K.closuretype(e, bad, K.EMPTY, K.IDSUB, true)
    @test any(j -> j.key != 0, e.tables.judgments)
    K.resetvalues!(e)
    @test all(j -> j.key == 0, e.tables.judgments)
end

@testset "declaration boundaries account for uninterned values" begin
    e = skipenv()
    st = e.store
    initial = K.livebytes(st)
    K.mkvar(e, 0, K.mksort(e, K.ZERO))
    @test K.livebytes(st) > initial
    # Exercise accounting without allocating gigabytes of argument slots.
    st.nargs = K.STORE_BUDGET ÷ sizeof(K.Value) + 1
    K.startdeclaration!(e)
    @test e.store !== st
    @test K.livebytes(e.store) == initial
end

@testset "conversion locals are fresh for both captures" begin
    e = skipenv()
    dom = K.mksort(e, K.ZERO)
    body = addnode!(e, K.Bound, 0)
    bind(env) = K.rec(e, K.mkbinder(e, true, false, body, dom, env, K.IDSUB))
    a = bind(K.EMPTY)
    x = K.binderfresh(e, a, a, dom)
    @test x == K.binderfresh(e, a, a, dom)
    @test x != K.binderlocal(e, dom)
    b = bind(K.pushenv(e, K.EMPTY, x))
    @test x != K.binderfresh(e, a, b, dom)
    @test x != K.binderfresh(e, b, a, dom)
end
