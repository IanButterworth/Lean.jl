# A closure may carry a pending substitution for index zero. This avoids
# constructing both the final environment and the instantiated result type.
struct PairScope
    env::Env
    sub::Int32
    arg::Value
end
PairScope(env::Env, sub::Int32) = PairScope(env, sub, NONE)

function paircapture(e, scope::PairScope, index::Int32)
    if !isnone(scope.arg)
        if iszero(index)
            return scope.arg
        end
        index -= Int32(1)
    end
    return inenv(index, envsize(e, scope.env)) ? envget(e, scope.env, index) : NONE
end

function matchesop(e, a, b, op::PairTest)
    if op.op == LevelEq
        return instantiatelevel(e, op.left, a.sub) == instantiatelevel(e, op.right, b.sub)
    elseif op.op == LevelsEq
        return instantiate(e, op.left, a.sub) == instantiate(e, op.right, b.sub)
    end
    x = paircapture(e, a, op.left)
    return !isnone(x) && x != UNUSED && x == paircapture(e, b, op.right)
end

# On the first visit compare directly. On the second, emit a conjunction of
# slot tests independent of the current environments, including failed tests.
mutable struct PairWalk
    budget::Int
    base::Int
    count::Int
    left::PairScope
    right::PairScope
end

function pairbound(e, w, i, j, depth)
    if i < depth || j < depth
        return i == j
    end
    return emitpair(e, w, PairTest(SlotEq, i - depth, j - depth))
end

function emitpair(e, w, op)
    if iszero(w.base)
        return matchesop(e, w.left, w.right, op)
    end
    if w.count == PAIR_TESTS
        return false
    end
    e.typepairs.code[w.base + w.count] = op
    w.count += 1
    return true
end

function pairleaf(e, w, a, b)
    if a.tag == SortTerm
        return (a.a == b.a && !leveldependent(a)) || emitpair(e, w, PairTest(LevelEq, a.a, b.a))
    elseif a.tag == ConstTerm && a.a == b.a
        return (a.b == b.b && !leveldependent(a)) || emitpair(e, w, PairTest(LevelsEq, a.b, b.b))
    end
    return a.a == b.a && a.b == b.b && a.c == b.c && a.tag in (NatLit, StrLit, BytesLit)
end

# Open both binders symbolically. Compare substituted levels at run time.
# Branches outside the fragment or beyond the walk budget go to NbE.
function walkpair(e, w::PairWalk, i::Int32, j::Int32, depth::Int32)::Bool
    w.budget -= 1
    if w.budget < 0
        return false
    end
    a, b = termnode(e, i), termnode(e, j)
    if a.tag != b.tag
        return false
    elseif a.tag == Bound
        return pairbound(e, w, a.a, b.a, depth)
    elseif a.tag == App
        return walkpair(e, w, a.a, b.a, depth) && walkpair(e, w, a.b, b.b, depth)
    elseif a.tag == Lam || a.tag == Pi
        return walkpair(e, w, a.a, b.a, depth) && walkpair(e, w, a.b, b.b, depth + Int32(1))
    elseif a.tag == Proj
        return a.a == b.a && a.b == b.b && walkpair(e, w, a.c, b.c, depth)
    end
    return pairleaf(e, w, a, b)
end

function runpair(e, base, count, a, b)
    if count < 0
        return false
    end
    for k in base:(base + count - 1)
        if !matchesop(e, a, b, e.typepairs.code[k])
            return false
        end
    end
    return true
end

# Both inputs are checked types. Cache programs, never their outcomes.
function typepair(e, i::Int32, a::PairScope, j::Int32, b::PairScope, binder::Bool)::Bool
    key = nodeword(i, j) | (UInt64(binder) << 63)
    slot = Int(scopehash(key) & UInt64(PAIR_SLOTS - 1)) + 1
    entry = e.typepairs.entries[slot]
    if entry.key != key
        e.typepairs.entries[slot] = PairEntry(key, PAIR_COLD)
        return walkpair(e, PairWalk(64, 0, 0, a, b), i, j, Int32(binder))
    end
    base = (slot - 1) * PAIR_TESTS + 1
    if entry.count == PAIR_COLD
        w = PairWalk(64, base, 0, a, b)
        count = walkpair(e, w, i, j, Int32(binder)) ? Int8(w.count) : PAIR_UNKNOWN
        entry = PairEntry(key, count)
        e.typepairs.entries[slot] = entry
    end
    return runpair(e, base, Int(entry.count), a, b)
end
