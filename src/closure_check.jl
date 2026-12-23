# All application spines use one judgment. Materialization is needed at
# conversion boundaries or when a consumer asks for a semantic value.
@inline function materialize(e, t::TypeClosure)::Value
    if iszero(t.id)
        return t.value
    end
    env = isnone(t.value) ? t.env : pushenv(e, t.env, t.value)
    return evaluate(e, t.id, env, t.sub)
end

@inline function syntaxtype(e, id, env, sub)
    node = termnode(e, id)
    return TypeClosure(id, isclosed(node) ? EMPTY : env, leveldependent(node) ? sub : IDSUB)
end

# Do not allocate a constant value to obtain its declared type.
function declaredtype(e, n, sub, check)
    d = get(e.declarations, n.a, nothing)
    if isnothing(d)
        undeclared(e, n.a)
    end
    levels = levellist(e, n.b)
    if length(levels) != length(declparams(e, d))
        reject("universe arity mismatch")
    end
    if check
        foreach(l -> checklevel(e, l), levels)
    end
    return TypeClosure(d.ty, EMPTY, substitution(e, d.paramsid, instantiate(e, n.b, sub)))
end

# Checked entries are scoped to the current semantic store. They never
# consult inferred-only results, and validation precedes publication.
@cycleinline function checkedclosure(e, id, n, env)::TypeClosure
    env = isclosed(n) ? EMPTY : env
    key = nodeword(id, leveldependent(n) ? e.paramsid : IDSUB)
    table = e.tables.judgments
    slot = Int(scopehash(key) & UInt64(length(table) - 1)) + 1
    prev = @inbounds table[slot]
    if prev.key == key && (prev.env == env || readsagree(e, prev.env, env, id, n))
        return prev.result
    end
    t = synthesize(e, id, n, env, IDSUB, true)
    @inbounds table[slot] = CheckedClosure(key, env, t)
    return t
end

@cycleinline function closuretype(e, id, env, sub, check)::TypeClosure
    n = termnode(e, id)
    if n.tag == Bound
        return TypeClosure(@boundtype(e, envget(e, env, n.a)))
    elseif n.tag == App && alphaactive(e)
        # Reuse the existing alpha-equivalent judgment cache for expensive
        # scopes. On a miss inferspine calls synthesize on the same node.
        return TypeClosure(infer(e, id, env, sub, check))
    elseif n.tag == App || n.tag == ConstTerm
        if check && !e.nomemo && sub == IDSUB
            return @checkedclosure(e, id, n, env)
        end
        return synthesize(e, id, n, env, sub, check)
    end
    return TypeClosure(infer(e, id, env, sub, check))
end

@cycleinline function checkedargument(e, dom, body, arg, env, sub, check)
    node = termnode(e, arg)
    if node.tag == Bound
        x = envget(e, env, node.a)
        if check && !(@defeq(e, @boundtype(e, x), materialize(e, dom)))
            mismatch(arg)
        end
        return readszero(termnode(e, body)) ? x : UNUSED
    end
    if check && !checksagainst(e, arg, env, sub, dom)
        mismatch(arg)
    end
    return readszero(termnode(e, body)) ? @evaluate(e, arg, env, sub, node) : UNUSED
end

@cycleinline function applybody(e, dom, body, capture, levels, arg, env, sub, check)
    x = @checkedargument(e, dom, body, arg, env, sub, check)
    n = termnode(e, body)
    if n.tag == Bound
        return TypeClosure(instbound(e, n.a, capture, x))
    end
    levels = leveldependent(n) ? levels : IDSUB
    if isclosed(n)
        return TypeClosure(body, EMPTY, levels)
    elseif n.tag == Pi
        return TypeClosure(body, pushenv(e, capture, x), levels)
    end
    return TypeClosure(body, capture, levels, x)
end

@noinline function applycomputed(e, t, arg, env, sub, check)
    p = topi(e, materialize(e, t))
    r = rec(e, p)
    dom = TypeClosure(Value(r.b))
    if r.typed
        x = @checkedargument(e, dom, r.a, arg, env, sub, check)
        return TypeClosure(instpi(e, p, x))
    end
    return @applybody(e, dom, r.a, Env(r.c), r.d, arg, env, sub, check)
end

# The same argument rule applies whether a Pi was visible in the file or
# was exposed by reduction. The latter may have a computed domain.
@cycleinline function applytype(e, t::TypeClosure, arg, env, sub, check)::TypeClosure
    if !iszero(t.id)
        n = termnode(e, t.id)
        if n.tag == Pi
            tick!(e)
            dom = syntaxtype(e, n.a, t.env, t.sub)
            return @applybody(e, dom, n.b, t.env, t.sub, arg, env, sub, check)
        end
    end
    return applycomputed(e, t, arg, env, sub, check)
end

function synthesize(e, id, n, env, sub, check)::TypeClosure
    tick!(e)
    if n.tag == ConstTerm
        return declaredtype(e, n, sub, check)
    end
    base = length(e.exprstack)
    head, _ = collectargs!(e, id)
    t = @closuretype(e, head, env, sub, check)
    for i in length(e.exprstack):-1:(base + 1)
        t = @applytype(e, t, e.exprstack[i], env, sub, check)
    end
    truncate!(e.exprstack, base)
    return t
end

function checksagainst(e, id, env, sub, want::TypeClosure)::Bool
    # In large shared DAGs retain the inferred lambda judgment for repeated uses.
    if termnode(e, id).tag == Lam && !alphaactive(e)
        return checklambda(e, id, env, sub, want)
    end
    return convertclosures(e, @closuretype(e, id, env, sub, true), want)
end

function convertclosures(e, a::TypeClosure, b::TypeClosure)::Bool
    if a == b
        return true
    end
    if !iszero(a.id) && !iszero(b.id) && typepair(e, a.id, pairscope(a), b.id, pairscope(b), false)
        return true
    end
    return defeq(e, materialize(e, a), materialize(e, b))
end

# Open each lambda and the corresponding Pi with the same generic local.
function checklambda(e, id, env, sub, want::TypeClosure)::Bool
    depth = e.depth
    result = checklambdain(e, id, env, sub, want)
    e.depth = depth
    return result
end

function checklambdain(e, id, env, sub, want)::Bool
    n = termnode(e, id)
    while n.tag == Lam
        tick!(e)
        sortof(e, n.a, env, sub, true)
        dom = syntaxtype(e, n.a, env, sub)
        x = binderlocal(e, materialize(e, dom))
        next = openexpected(e, want, dom, x)
        if isnothing(next)
            return false
        end
        e.depth += 1
        env = pushenv(e, env, readszero(termnode(e, n.b)) ? x : UNUSED)
        want = next
        id = n.b
        n = termnode(e, id)
    end
    return checksagainst(e, id, env, sub, want)
end

function openexpected(e, want, dom, x)::Union{Nothing, TypeClosure}
    if !iszero(want.id)
        n = termnode(e, want.id)
        if n.tag == Pi
            if !convertclosures(e, dom, syntaxtype(e, n.a, want.env, want.sub))
                return nothing
            end
            return syntaxtype(e, n.b, pushenv(e, want.env, x), want.sub)
        end
    end
    t = materialize(e, want)
    p = ispi(e, t) ? t : whnf(e, t)
    if !ispi(e, p) || !defeq(e, materialize(e, dom), binderdom(e, p))
        return nothing
    end
    return TypeClosure(instpi(e, p, x))
end
pairscope(t::TypeClosure) = PairScope(t.env, t.sub, t.value)
