# The same type as a native Nat operation and a body that ignores its second
# operand. None of the six shortcut names alone justifies folding this body.
function projectingop!(x, op)
    natname = NAT.nat
    name = name!(x, op, natname)
    nat = econst!(x, natname)
    type = epi!(x, nat, epi!(x, nat, nat))
    def!(x, name, type, elam!(x, nat, elam!(x, nat, ebvar!(x, 1))))
    return econst!(x, name)
end
@testset "unverified fuel recursion uses its exported body" begin
    for op in K.FUEL_OPS
        left = (x, i) -> eapp!(x, projectingop!(x, String(op)), enat!(x, 9), enat!(x, 4))
        folded = (x, i) -> enat!(x, getproperty((; div = 2, mod = 1, gcd = 1, land = 0, lor = 13, xor = 13), op))
        @test equal(NATLINES, left, natlit(9)) == 0
        @test equal(NATLINES, left, folded) == 1
    end
end

# Build a symbolic branch independently of the concrete encoding of a loop.
function symbolicbranch()
    e = skipenv()
    nat = K.internname!(e.parts, Int32(1), "Nat")
    e.nat = (nat, K.internname!(e.parts, nat, "zero"), K.internname!(e.parts, nat, "succ"))
    n, z, succ = (K.mkconst(e, id, K.NOLEVELS) for id in e.nat)
    e.constructors[e.nat[2]] = (nat, Int32(0), Int32(0))
    e.constructors[e.nat[3]] = (nat, Int32(0), Int32(1))
    e.native[K.internname!(e.parts, nat, "add")] = :add
    x, y, r = (K.mkvar(e, i, n) for i in 0:2)
    a = K.Arithmetic(e, n, z, succ, x, y)
    empty = K.NONE
    return K.FuelAudit(a, :div, [x, y], r, empty, 0, empty, (empty, empty, empty), K.BranchFact[])
end
@testset "fuel recursion keeps branch and frame evidence local" begin
    t = symbolicbranch()
    a = t.a
    x, y = a.x, a.y
    step = K.operation(t, :add, x, K.small(t, 1))
    K.obligation(t, step, K.s(a, x), (:ble, x, y, true))
    @test K.comparefact(t, :ble, x, y)
    @test_throws K.UnsupportedRecursion K.comparefact(t, :ble, y, x)
    K.obligation(t, step, K.s(a, x), (:ble, x, y, false))
    @test !K.comparefact(t, :ble, x, y)
    @test_throws K.UnsupportedRecursion K.obligation(t, step, x)
    @test_throws K.UnsupportedRecursion K.comparefact(t, :ble, x, y)
    proof = K.mkvar(a.e, 3, a.nat)
    @test_throws K.UnsupportedRecursion K.symbolic(t, proof, 0)
    K.recordframe!(t, x, Int32(2), a.succ)
    @test_throws K.UnsupportedRecursion K.recordframe!(t, y, Int32(2), a.succ)
    @test_throws K.UnsupportedRecursion K.recordframe!(t, x, Int32(3), a.succ)
    @test_throws K.UnsupportedRecursion K.recordframe!(t, x, Int32(2), a.zero)
end
