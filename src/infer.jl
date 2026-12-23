# Type inference. `infer` types an expression in an environment of values;
# with `check` it also verifies the expression. `valuetype` types a value.

# Checked results also depend on the declared universe parameters.
function infersub(e::ExportEnv, n::Node, sub::Int32, check::Bool)::Int32
    if !(leveldependent(n))
        return IDSUB
    end
    return check ? e.paramsid : sub
end

# As in `evalopen`, a scope that agrees with the last one on every slot
# the application reads has the same type.
@cycleinline function inferopen(e::ExportEnv, id::Int32, n::Node, env::Env, sub::Int32, check::Bool)::Value
    if isempty(env)
        reject("free de Bruijn index")
    end
    key = nodeword(id, infersub(e, n, sub, check)) | (UInt64(check) << 63)
    window = e.tables.inferagrees
    slot = scopeslot(window, scopehash(key))
    entry = @inbounds window.entries[slot]
    if entry.key == key
        last = entry.val
        previous = Env(last >> 32)
        if previous == env
            return Value(last % UInt32)
        end
        if readsagree(e, previous, env, id, n)
            return Value(last % UInt32)
        end
    end
    return inferopenmiss(e, env, sub, key, slot)
end

@cycleinline function infer(e::ExportEnv, id::Int32, env::Env, sub::Int32, check::Bool)::Value
    n = termnode(e, id)
    if n.tag == Bound
        v = envget(e, env, n.a)
        return @boundtype(e, v)
    end
    if n.tag == App && !isclosed(n)
        return @inferopen(e, id, n, env, sub, check)
    end
    key, h = evalkey(n, id, env, infersub(e, n, sub, check))
    known = check ? getvalue(e, Val(:checked), key, h) : getvalue(e, Val(:inferred), key, h)
    if !(isnone(known))
        return known
    end
    return infermiss(e, id, n, env, sub, check, key, h)
end
# Kept out of line so the memo hit path of `infer` stays small.
@noinline function infermiss(
        e::ExportEnv,
        id::Int32,
        n::Node,
        env::Env,
        sub::Int32,
        check::Bool,
        key::Key,
        h::UInt64,
    )::Value
    known = check ? NONE : checkedtype(e, id, n, env, sub)
    if !(isnone(known))
        return known
    end
    if alphaactive(e)
        return inferbinderalpha(e, id, n, env, sub, check, key, h)
    end
    return inferdirect(e, id, n, env, sub, check, key, h)
end

@noinline function inferbinderalpha(
        e::ExportEnv,
        id::Int32,
        n::Node,
        env::Env,
        sub::Int32,
        check::Bool,
        key::Key,
        h::UInt64,
    )::Value
    known, alphakey, slot = alphalookup(e, id, env, infersub(e, n, sub, check), check ? ALPHA_CHECK : ALPHA_INFER)
    if !(isnone(known))
        return known
    end
    value = inferdirect(e, id, n, env, sub, check, key, h)
    return alpharemember!(e, alphakey, slot, id, env, value)
end

# The inference key already describes the caller's scope. A closed term uses the empty scope.
function inferdirect(e::ExportEnv, id::Int32, n::Node, env::Env, sub::Int32, check::Bool, key::Key, h::UInt64)
    ty = infernode(e, id, n, isclosed(n) ? EMPTY : env, sub, check)
    return inferstore!(e, key, h, ty, check)
end
function inferstore!(e::ExportEnv, key::Key, h::UInt64, v::Value, check::Bool)::Value
    return check ? putvalue!(e, Val(:checked), key, h, v) : putvalue!(e, Val(:inferred), key, h, v)
end
# A checked type is the type unchecked inference would compute under the identity substitution.
function checkedtype(e::ExportEnv, id::Int32, n::Node, env::Env, sub::Int32)::Value
    if leveldependent(n) && sub != IDSUB
        return NONE
    end
    key, h = evalkey(n, id, env, infersub(e, n, IDSUB, true))
    return getvalue(e, Val(:checked), key, h)
end
function sharedprefix(n::Node)
    return usecount(n) >= 2 && shortspinelength(n) < SPINE_LIMIT
end
# Stop at a shared partial application and reuse its checked type. Saturated
# lengths stay iterative, so the additional recursion is bounded per spine.
@inline function collectargs!(e::ExportEnv, id::Int32)
    n = termnode(e, id)
    while n.tag == App
        pushstack!(e, Val(:exprstack), n.b)
        id = n.a
        n = termnode(e, id)
        if sharedprefix(n)
            break
        end
    end
    return id, n
end
@cycleinline function inferspine(e::ExportEnv, id::Int32, app::Node, env::Env, sub::Int32, check::Bool)::Value
    return materialize(e, synthesize(e, id, app, env, sub, check))
end
@cycleinline function infernode(e::ExportEnv, id::Int32, n::Node, env::Env, sub::Int32, check::Bool)::Value
    tick!(e)
    if n.tag == App
        return inferspine(e, id, n, env, sub, check)
    end
    if n.tag == Lam
        return inferlambda(e, id, n, env, sub, check)
    end
    if n.tag == Pi
        return inferpi(e, n, env, sub, check)
    end
    if n.tag == LetTerm
        return inferlet(e, n, env, sub, check)
    end
    return infernoncompound(e, n, env, sub, check)
end
# Projections, annotations and leaves.
function infernoncompound(e::ExportEnv, n::Node, env::Env, sub::Int32, check::Bool)::Value
    if n.tag == Proj
        if check
            infer(e, n.c, env, sub, true)
        end
        return projtype(e, n.a, n.b, @evaluate(e, n.c, env, sub))
    end
    if n.tag == Annot
        return infer(e, n.a, env, sub, check)
    end
    return inferleaf(e, n, sub, check)
end
# The high bit distinguishes checked judgments. In that case the key
# carries the declaration's parameter list, so pass the actual substitution too.
@noinline function inferopenmiss(e::ExportEnv, env::Env, sub::Int32, key::UInt64, slot::Int)::Value
    id = (key >> 32) % Int32 & typemax(Int32)
    check = !iszero(key >> 63)
    n = termnode(e, id)
    v = if alphaactive(e)
        inferopenalpha(e, id, n, env, sub, check)
    else
        tick!(e)
        @inferspine(e, id, n, env, sub, check)
    end
    @inbounds e.tables.inferagrees.entries[slot] = ScopeSlot(key, word(env) << 32 | word(v))
    return v
end

# Try an exact prior judgment before repeating inference in a shifted scope.
@noinline function inferopenalpha(e::ExportEnv, id::Int32, n::Node, env::Env, sub::Int32, check::Bool)::Value
    known, key, slot = alphalookup(e, id, env, infersub(e, n, sub, check), check ? ALPHA_CHECK : ALPHA_INFER)
    if !(isnone(known))
        return known
    end
    value = @infernode(e, id, n, env, sub, check)
    return alpharemember!(e, key, slot, id, env, value)
end
function infer(e::ExportEnv, id::Integer, s::Scope, check::Bool = true)
    return infer(e, Int32(id), s.env, s.sub, check)
end

# Constants, sorts and literals; kept out of line with their allocations.
@noinline function inferleaf(e::ExportEnv, n::Node, sub::Int32, check::Bool)::Value
    if n.tag == ConstTerm
        return inferconst(e, n, sub, check)
    end
    if n.tag == SortTerm
        return infersort(e, n.a, sub, check)
    end
    if n.tag == NatLit
        return naturals(e)
    end
    if n.tag == StrLit
        return strings(e)
    end
    if n.tag == BytesLit
        return bytearraytype(e)
    end
    return decline("inference of $(n.tag)")
end
function naturals(e::ExportEnv)::Value
    if !(first(e.nat) != 0)
        id = get(e.parts, (Int32(1), "Nat"), Int32(0))
        if id in e.unsafenames
            undeclared(e, id)
        end
        decline("natural literal without validated Nat")
    end
    return mkconst(e, first(e.nat), Int32(1))
end
function strings(e::ExportEnv)::Value
    stringops!(e)
    return mkconst(e, first(e.stringops), Int32(1))
end
function infersort(e::ExportEnv, level::Int32, sub::Int32, check::Bool)::Value
    if check
        checklevel(e, level)
    end
    return mksort(e, universe!(e.universes, LSucc, instantiatelevel(e, level, sub)))
end
function inferconst(e::ExportEnv, n::Node, sub::Int32, check::Bool)::Value
    return materialize(e, declaredtype(e, n, sub, check))
end
# Every universe parameter must be declared by the checked declaration.
function checklevel(e::ExportEnv, level::Int32)
    if !(e.universes.hasparams[level])
        return
    end
    n = e.universes.nodes[level]
    if n.tag == LParam
        if !(n.a in e.params)
            reject("unbound universe parameter")
        end
    end
    if n.tag in (LSucc, LMax, LIMax)
        checklevel(e, n.a)
    end
    if n.tag in (LMax, LIMax)
        checklevel(e, n.b)
    end
    return nothing
end
function consttype(e::ExportEnv, c::Value)::Value
    known = gettype(e, c)
    if !(isnone(known))
        return known
    end
    name, levels = constname(e, c), constlevels(e, c)
    d = get(e.declarations, name, nothing)
    if isnothing(d)
        undeclared(e, name)
    end
    ty = evaluate(e, d.ty, scope(e, d.paramsid, levels))
    return settype!(e, c, ty)
end

# A local standing for a binder of type `dom` at the current depth. Sibling
# scopes reuse it; nested scopes have a different depth.
function binderlocal(e::ExportEnv, dom::Value)::Value
    depth = e.depth
    # A bounded last-domain window accelerates, but never replaces, interning.
    if depth < LOCAL_HISTORY
        last = @inbounds e.store.localhistory[depth + 1]
        if last >> 32 == word(dom)
            return Value(last % UInt32)
        end
    end
    key = LocalKey(depth, dom)
    h = keyhash(key)
    known = getvalue(e, Val(:locals), key, h)
    v = isnone(known) ? putvalue!(e, Val(:locals), key, h, mkvar(e, depth, dom)) : known
    if depth < LOCAL_HISTORY
        @inbounds e.store.localhistory[depth + 1] = nodeword(ordinal(dom), ordinal(v))
    end
    return v
end
function underbinder(e::ExportEnv, body::Int32, env::Env, sub::Int32, dom::Value, check::Bool)::Value
    x = readszero(termnode(e, body)) ? binderlocal(e, dom) : UNUSED
    return inferboundbody(e, body, env, sub, x, check)
end

# A failed check abandons the declaration and a failed probe restores the
# depth, so the depth needs no exception handler here.
function inferboundbody(e::ExportEnv, body::Int32, env::Env, sub::Int32, x::Value, check::Bool)::Value
    e.depth += 1
    t = infer(e, body, pushenv(e, env, x), sub, check)
    e.depth -= 1
    return t
end
function inferlambda(e::ExportEnv, id::Int32, n::Node, env::Env, sub::Int32, check::Bool)::Value
    if check
        sortof(e, n.a, env, sub, true)
    end
    dom = @evaluate(e, n.a, env, sub)
    if check
        underbinder(e, n.b, env, sub, dom, true)
    end
    return mkbinder(e, true, true, n.b, dom, trim(e, env, id), sub)
end
function inferpi(e::ExportEnv, n::Node, env::Env, sub::Int32, check::Bool)::Value
    s1 = sortof(e, n.a, env, sub, check)
    dom = readszero(termnode(e, n.b)) ? @evaluate(e, n.a, env, sub) : UNUSED
    s2 = @ensuresort(e, underbinder(e, n.b, env, sub, dom, check))
    return mksort(e, universe!(e.universes, LIMax, s1, s2))
end
function inferlet(e::ExportEnv, n::Node, env::Env, sub::Int32, check::Bool)::Value
    if check
        sortof(e, n.a, env, sub, true)
        if !checksagainst(e, n.b, env, sub, syntaxtype(e, n.a, env, sub))
            reject("let value type mismatch")
        end
    end
    value = readszero(termnode(e, n.c)) ? @evaluate(e, n.b, env, sub) : UNUSED
    return infer(e, n.c, pushenv(e, env, value), sub, check)
end
# A failed argument check, reported out of line.
@noinline mismatch(arg::Int32) = reject("type mismatch at expression $(arg - 1)")
@noinline function reducetopi(e::ExportEnv, t::Value)::Value
    p = whnf(e, t)
    if !(ispi(e, p))
        reject("application of a non-function")
    end
    return p
end
function sortof(e::ExportEnv, id::Int32, env::Env, sub::Int32, check::Bool)::Int32
    return @ensuresort(e, infer(e, id, env, sub, check))
end
function sortof(e::ExportEnv, id::Integer, s::Scope, check::Bool = true)
    return sortof(e, Int32(id), s.env, s.sub, check)
end

function valuetype(e::ExportEnv, v::Value)::Value
    r = rec(e, v)
    k = r.kind
    if k == KVAR
        return Value(r.b)
    end
    if k == KCONST
        return consttype(e, v)
    end
    if k == KAPP
        return spinetype(e, v)
    end
    if k == KBINDER
        return bindervaluetype(e, v)
    end
    return othervaluetype(e, v, k)
end
# Sorts, literals, delayed values and projections.
function othervaluetype(e::ExportEnv, v::Value, k::UInt8)::Value
    if k in (KSORT, KNAT, KBIGNAT, KSTR)
        return leaftype(e, v, k)
    end
    if k == KDELAYED
        return valuetype(e, @force(e, v))
    end
    if k == KPROJ
        return projvaluetype(e, v)
    end
    return error("type of a sentinel")
end
function bindervaluetype(e::ExportEnv, v::Value)::Value
    known = gettype(e, v)
    if !(isnone(known))
        return known
    end
    return settype!(e, v, bindertype(e, v))
end
# Types of sorts and literals, kept out of line with their table updates.
@noinline function leaftype(e::ExportEnv, v::Value, k::UInt8)::Value
    if k == KSORT
        return mksort(e, universe!(e.universes, LSucc, sortlevel(e, v)))
    end
    return k == KSTR ? strings(e) : naturals(e)
end
function spinetype(e::ExportEnv, v::Value)::Value
    known = gettype(e, v)
    if !(isnone(known))
        return known
    end
    r = rec(e, v)
    t = valuetype(e, Value(r.a))
    args = e.store.args
    for j in 1:(r.c)
        p = @topi(e, t)
        @inbounds arg = args[r.b + j]
        t = @instpi(e, p, arg)
    end
    if !(e.nomemo)
        settype!(e, v, t)
    end
    return t
end
function projvaluetype(e::ExportEnv, v::Value)::Value
    known = gettype(e, v)
    if !(isnone(known))
        return known
    end
    r = rec(e, v)
    t = projtype(e, r.a, r.b, Value(r.c))
    if !(e.nomemo)
        settype!(e, v, t)
    end
    return t
end
function bindertype(e::ExportEnv, b::Value)::Value
    r = rec(e, b)
    dom = @force(e, Value(r.b))
    if !(r.pi)
        return mkbinder(e, true, true, r.a, dom, Env(r.c), r.d)
    end
    s1 = @ensuresort(e, valuetype(e, dom))
    x = binderlocal(e, dom)
    e.depth += 1
    s2 = @ensuresort(e, valuetype(e, enter(e, b, x)))
    e.depth -= 1
    return mksort(e, universe!(e.universes, LIMax, s1, s2))
end
# The sort of the type of `v`.
valuesort(e::ExportEnv, v::Value)::Int32 = @ensuresort(e, valuetype(e, v))
isprop(e::ExportEnv, ty::Value)::Bool = ueq(e.universes, valuesort(e, ty), ZERO)

# The type of field `index` of `source`, a value of a structure type.
function projtype(e::ExportEnv, name::Int32, index::Int32, source::Value)::Value
    ty = whnf(e, valuetype(e, source))
    head = headval(e, ty)
    st = projstructure(e, name, index, head)
    args = arguments(e, ty)
    if !(length(args) == st.nparams)
        reject("projection source type mismatch")
    end
    r = consttype(e, mkconst(e, st.ctor, constlevels(e, head)))
    for x in args
        r = @instpi(e, @topi(e, r), x)
    end
    return fieldtype(e, r, name, index, source, (!e.renovation && isprop(e, ty)))
end
# The structure a projection reads from, rejecting a source that is not one of its values.
function projstructure(e::ExportEnv, name::Int32, index::Int32, head::Value)
    if !(isconst(e, head) && constname(e, head) == name)
        reject("projection source type mismatch")
    end
    st = get(e.structures, name, nothing)
    if isnothing(st)
        reject("projection from non-structure")
    end
    if !st.projections
        reject("projection from non-structure")
    end
    if !(0 <= index < st.nfields)
        reject("projection index out of bounds")
    end
    return st
end
function fieldtype(e::ExportEnv, r::Value, name::Int32, index::Int32, source::Value, prop::Bool)::Value
    for i in 0:(index - 1)
        p = @topi(e, r)
        reads = readszero(e.nodes[binderbody(e, p)])
        if reads && prop && !isprop(e, binderdom(e, p))
            if usesbound(e, binderbody(e, p), 0)
                reject("dependent projection past data in proposition")
            end
            reads = false
        end
        r = @instpi(e, p, reads ? mkproj(e, name, Int32(i), source) : UNUSED)
    end
    p = @topi(e, r)
    if prop && !isprop(e, binderdom(e, p))
        reject("data projection from proposition")
    end
    return binderdom(e, p)
end

# Masks conservatively saturate for expressions deeper than 64 binders.
# Confirm the dependency before rejecting a projection past data in Prop.
@noinline function usesbound(e::ExportEnv, id::Int32, idx::Int)::Bool
    todo = Tuple{Int32, Int}[(id, idx)]
    seen = Set{Tuple{Int32, Int}}()
    while !isempty(todo)
        if boundstep!(e, todo, seen, pop!(todo))
            return true
        end
    end
    return false
end
# A node of the dependency search: an expression and the bound index it is looked up under.
const BoundItem = Tuple{Int32, Int}
# Whether `item` is the dependency itself; otherwise queue the children that may read it.
function boundstep!(e::ExportEnv, todo::Vector{BoundItem}, seen::Set{BoundItem}, item::BoundItem)::Bool
    id, idx = item
    f = exprfacts(e, id)
    if idx >= f.support
        return false
    end
    if idx == f.support - 1
        return true
    end
    if idx < 64 && iszero((f.mask >> idx) & 1)
        return false
    end
    if item in seen
        return false
    end
    push!(seen, item)
    boundchildren!(todo, e.nodes[id], idx)
    return false
end
function boundchildren!(todo::Vector{Tuple{Int32, Int}}, n::Node, idx::Int)
    if n.tag == App
        push!(todo, (n.a, idx), (n.b, idx))
    elseif n.tag in (Lam, Pi)
        push!(todo, (n.a, idx), (n.b, idx + 1))
    elseif n.tag == LetTerm
        push!(todo, (n.a, idx), (n.b, idx), (n.c, idx + 1))
    elseif n.tag == Proj || n.tag == Annot
        push!(todo, (n.tag == Proj ? n.c : n.a, idx))
    end
    return nothing
end
