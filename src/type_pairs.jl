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

function matchingcapture(e, a, b, op::CaptureTest)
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
    op = CaptureTest(i - depth, j - depth)
    if iszero(w.base)
        return matchingcapture(e, w.left, w.right, op)
    end
    if w.count == PAIR_TESTS
        return false
    end
    e.typepairs.code[w.base + w.count] = op
    w.count += 1
    return true
end

# Open both binders symbolically. Only raw constructor equality is used.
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
    return a.a == b.a && a.b == b.b && a.c == b.c && a.tag in (SortTerm, ConstTerm, NatLit, StrLit, BytesLit)
end

function runpair(e, base, count, a, b)
    if count < 0
        return false
    end
    for k in base:(base + count - 1)
        if !matchingcapture(e, a, b, e.typepairs.code[k])
            return false
        end
    end
    return true
end

# Both inputs are checked types. Different universe substitutions require
# ordinary conversion unless both terms are independent of levels.
function typepair(e, i::Int32, a::PairScope, j::Int32, b::PairScope, binder::Bool)::Bool
    if a.sub != b.sub && (leveldependent(termnode(e, i)) || leveldependent(termnode(e, j)))
        return false
    end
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

# Check both premises of application before comparing its dependent result.
# On a miss, reuse the checked prefix and argument in ordinary conversion.
function checkpairapp(e, app, env, sub, ty, want)::Bool
    tick!(e)
    t = infer(e, app.a, env, sub, true)
    p, r, _, x = preparearg(e, t, app.b, env, sub, true)
    if !r.typed && typepair(e, r.a, PairScope(Env(r.c), r.d, x), ty, want, false)
        return true
    end
    return defeq(e, instpi(e, p, x), evaluate(e, ty, want.env, want.sub))
end

function pairedarg(e, arg, env, sub, check, ty, capture, levels, body)
    app = termnode(e, arg)
    if check && app.tag == App && !isclosed(app) && termnode(e, app.a).tag != Lam
        if !checkpairapp(e, app, env, sub, ty, PairScope(capture, levels))
            mismatch(arg)
        end
        return readszero(body) ? evaluate(e, arg, env, sub) : UNUSED
    end
    dom = evaluate(e, ty, capture, levels)
    return spinearg(e, arg, env, sub, check, dom, body)
end
