# Exact linear probing; a zero payload marks a vacant slot.
struct Entry
    first::UInt64
    second::UInt32
    val::UInt32
end
struct ScopeSlot
    key::UInt64
    val::UInt64
end
# Bounded recent scopes: collisions evict, but a hit matches the full key.
struct ScopeWindow
    entries::Memory{ScopeSlot}
    mask::UInt64
end
function ScopeWindow(n::Int)
    return ScopeWindow(zeromemory(ScopeSlot, n), UInt64(n - 1))
end
# A window is fixed for the lifetime of a declaration. Its slot survives
# recursive calls, though the contents may have been evicted.
@inline scopeslot(m::ScopeWindow, h::UInt64) = (h & m.mask) % Int + 1
function clear!(m::ScopeWindow)
    return (zerofill!(m.entries); nothing)
end
function memoget(m::ScopeWindow, key::UInt64, h::UInt64)::UInt64
    x = @inbounds m.entries[scopeslot(m, h)]
    return x.key == key ? x.val : UInt64(0)
end
function scopeput!(m::ScopeWindow, key::UInt64, h::UInt64, v::UInt64)
    @inbounds m.entries[scopeslot(m, h)] = ScopeSlot(key, v)
    return nothing
end
# Value handles are nonnegative Int32s. Store the occupied bit in the
# low handle's sign bit and the boolean result in the high sign bit.
struct FlagSlot
    bits::UInt64
end
const FLAG_PRESENT = UInt64(1) << 31
const FLAG_RESULT = UInt64(1) << 63
@inline vacant(x) = iszero(x.val)
@inline vacant(x::FlagSlot) = iszero(x.bits)
@inline flagkey(x::FlagSlot) = x.bits & ~(FLAG_PRESENT | FLAG_RESULT)
@inline slothash(x::FlagSlot) = scopehash(flagkey(x))
@inline matches(x::FlagSlot, key::UInt64) = flagkey(x) == key
@inline function makeslot(::Type{FlagSlot}, key::UInt64, flag::Bool)
    return FlagSlot(key | FLAG_PRESENT | (UInt64(flag) << 63))
end

mutable struct Memo{S <: Union{Entry, ScopeSlot, FlagSlot}}
    entries::Memory{S}
    count::Int
    # The capacity a table starts with and returns to when recycled.
    base::Int
    const space::Space
end
function Memo{S}(n::Int) where {S}
    return Memo{S}(zeromemory(S, n), 0, n, Space())
end
function Memo(n::Int = 1024)
    return Memo{Entry}(n)
end
function Base.length(m::Memo)
    return m.count
end
function clear!(m::Memo)
    if m.count == 0
        return
    end
    zerofill!(m.entries)
    m.count = 0
    return nothing
end
# The smallest power of two that is at least `n`.
function pow2ceil(n::Int)
    return n <= 1 ? 1 : 1 << (64 - leading_zeros(n - 1))
end
# Empty a scratch table. One that grew beyond what its last user needed is
# replaced by a vacant table of that size, so later clears do not rewrite
# memory that no group fills.
function recycle!(m::Memo{S}) where {S}
    n = max(m.base, pow2ceil(4m.count))
    if !(n < length(m.entries))
        return clear!(m)
    end
    m.entries = vacated(m.space, m.entries, n)
    m.count = 0
    return nothing
end

# Use the 32-bit key component as the CRC seed. The table compares all 96 key bits.
@inline pairhash(a::UInt64, b::UInt32)::UInt64 = mix(UInt64(b), a)
const Key = Tuple{UInt64, UInt32}
@inline function keyhash(k::Key)
    return pairhash(k[1], k[2])
end
@inline function scopehash(key::UInt64)
    return mix(UInt64(0xffffffff), key)
end
function slothash(x::Entry)
    return pairhash(x.first, x.second)
end
function slothash(x::ScopeSlot)
    return scopehash(x.key)
end
function matches(x::Entry, k::Key)
    return x.first == k[1] && x.second == k[2]
end
function matches(x::ScopeSlot, k::UInt64)
    return x.key == k
end
function makeslot(::Type{Entry}, k::Key, v::UInt32)
    return Entry(k[1], k[2], v)
end
function makeslot(::Type{ScopeSlot}, k::UInt64, v::UInt64)
    return ScopeSlot(k, v)
end
# Bounded exact-key cache for trimmed environments; collisions evict.
struct TrimWindow
    entries::Memory{Entry}
end
function TrimWindow(n::Int)
    return TrimWindow(zeromemory(Entry, n))
end
function clear!(m::TrimWindow)
    return (zerofill!(m.entries); nothing)
end
function memoget(m::TrimWindow, key::Key, h::UInt64)::UInt32
    x = @inbounds m.entries[Int(h & (length(m.entries) - 1)) + 1]
    return matches(x, key) ? x.val : UInt32(0)
end
function memoput!(m::TrimWindow, key::Key, h::UInt64, v::UInt32)::Bool
    @inbounds m.entries[Int(h & (length(m.entries) - 1)) + 1] = makeslot(Entry, key, v)
    return false
end

# Closed judgments survive scoped resets. Open judgments include an
# environment handle and cannot displace a closed entry. Both generations
# belong to the value store and must be cleared before handles are reused.
struct TermCache
    closed::Memo{Entry}
    scoped::Memo{Entry}
end
TermCache(size::Int) = TermCache(Memo(size), Memo(size))

@inline generation(m::TermCache, key::Key) = iszero(key[2]) ? m.closed : m.scoped
@inline memoget(m::TermCache, key::Key, h::UInt64) = memoget(generation(m, key), key, h)
@inline function memoput!(m::TermCache, key::Key, h::UInt64, v::UInt32)
    return memoput!(generation(m, key), key, h, v)
end
function clear!(m::TermCache)
    clear!(m.scoped)
    return clear!(m.closed)
end
function recycle!(m::TermCache)
    recycle!(m.scoped)
    return recycle!(m.closed)
end
function grow!(m::TermCache, scratch::Space)
    table = 2m.scoped.count > length(m.scoped.entries) ? m.scoped : m.closed
    return grow!(table, scratch)
end

# The payload stored under the key, or zero.
function memoget(m::Memo{Entry}, key::Key, h::UInt64)
    return memopayload(m.entries, key, h)
end
function memoget(m::Memo{ScopeSlot}, key::UInt64, h::UInt64)
    return memopayload(m.entries, key, h)
end
function memopayload(entries::Memory, key, h::UInt64)
    mask = length(entries) - 1
    i = (h & mask) % Int + 1
    return @inbounds while true
        x = entries[i]
        if vacant(x) || matches(x, key)
            return x.val
        end
        i = (i & mask) + 1
    end
end
# Store a nonzero payload and tell the caller if the table needs to grow.
function memoput!(m::Memo{S}, key, h::UInt64, v)::Bool where {S}
    entries = m.entries
    mask = length(entries) - 1
    i = (h & mask) % Int + 1
    x = makeslot(S, key, v)
    return @inbounds while true
        old = entries[i]
        if vacant(old)
            entries[i] = x
            m.count += 1
            return 2m.count > length(entries)
        end
        if matches(old, key)
            entries[i] = x
            return false
        end
        i = (i & mask) + 1
    end
end
# Grow probe tables in larger steps than the append-only store. Rehashing
# touches every occupied slot even when the backing space grows in place.
function tablesize(n::Int)
    if n < 1 << 20
        return 8n
    end
    return max(1 << 24, 2n)
end
# Environment, application and conversion tables use compact slots. Skip
# intermediate rehashes once these compact handle tables reach four million
# slots. Beyond that jump resume doubling to bound the unused space.
function internsize(n::Int)
    return 1 << 22 <= n < 1 << 25 ? 1 << 26 : tablesize(n)
end
# Rehash into a table of the next size; `scratch` may stage the old entries.
function grow!(m::Memo{S}, scratch::Space) where {S}
    n = length(m.entries)
    capacity = S === FlagSlot ? internsize(n) : tablesize(n)
    old, entries = regrown(m.space, scratch, m.entries, capacity)
    mask = length(entries) - 1
    for x in old
        if vacant(x)
            continue
        end
        i = (slothash(x) & mask) % Int + 1
        while !vacant(@inbounds entries[i])
            i = (i & mask) + 1
        end
        @inbounds entries[i] = x
    end
    m.entries = entries
    return nothing
end

# Interned environments by head value and tail. A slot holds only the
# environment handle, zero when vacant; a probe compares the stored record.
mutable struct EnvTable
    slots::Memory{UInt32}
    count::Int
    const space::Space
end
function EnvTable(n::Int)
    return EnvTable(zeromemory(UInt32, n), 0, Space())
end
function Base.length(m::EnvTable)
    return m.count
end
function clear!(m::EnvTable)
    if m.count == 0
        return
    end
    zerofill!(m.slots)
    m.count = 0
    return nothing
end
# Pack the two 32-bit handles in record order so an exact match on
# little-endian machines can compare both with a single load.
envpair(head::Value, tail::Env) = word(head) | (word(tail) << 32)
envhash(head::Value, tail::Env)::UInt64 = scopehash(envpair(head, tail))
# Return the interned environment or zero, and the slot where it belongs.
function envlookup(m::EnvTable, envs::Memory{EnvRec}, head::Value, tail::Env)::Tuple{UInt32, Int}
    slots = m.slots
    mask = length(slots) - 1
    i = (envhash(head, tail) & mask) % Int + 1
    return @inbounds while true
        x = slots[i]
        if iszero(x)
            return x, i
        end
        r = envs[x]
        if envpair(r.head, r.tail) == envpair(head, tail)
            return x, i
        end
        i = (i & mask) + 1
    end
end
# The supplied slot must still be vacant.
function envinsert!(m::EnvTable, slot::Int, env::UInt32)::Bool
    @inbounds m.slots[slot] = env
    m.count += 1
    return 2m.count > length(m.slots)
end
function grow!(m::EnvTable, scratch::Space, envs::Memory{EnvRec})
    old, m.slots = regrown(m.space, scratch, m.slots, internsize(length(m.slots)))
    mask = length(m.slots) - 1
    for x in old
        if iszero(x)
            continue
        end
        r = @inbounds envs[x]
        i = (envhash(r.head, r.tail) & mask) % Int + 1
        while !iszero(@inbounds m.slots[i])
            i = (i & mask) + 1
        end
        @inbounds m.slots[i] = x
    end
    return nothing
end

# Typed access to the table named by `t`, a field of the checker's tables.
# A value or environment payload is its handle; flag slots reserve
# two bits for presence and result.
function table(e, ::Val{F}) where {F}
    return getfield(e.tables, F)
end
@noinline growtable!(e, t::Val) = (grow!(table(e, t), e.rehash); release!(e.rehash))
# Grow the checker's own memo named by `t`.
@noinline growfield!(e, ::Val{F}) where {F} = (grow!(getfield(e, F), e.rehash); release!(e.rehash))
getvalue(e, t::Val, k::Union{Key, UInt64}, h::UInt64)::Value = Value(memoget(table(e, t), k, h) % Int32)
function putvalue!(e, t::Val, k::Key, h::UInt64, v::Value)::Value
    if memoput!(table(e, t), k, h, word(v) % UInt32)
        growtable!(e, t)
    end
    return v
end
function putvalue!(e, t::Val, k::UInt64, h::UInt64, v::Value)::Value
    if memoput!(table(e, t), k, h, word(v))
        growtable!(e, t)
    end
    return v
end
getenv(e, t::Val, k::Key, h::UInt64)::Env = Env(memoget(table(e, t), k, h) % Int32)
function putenv!(e, t::Val, k::Key, h::UInt64, env::Env)::Env
    if memoput!(table(e, t), k, h, word(env) % UInt32)
        growtable!(e, t)
    end
    return env
end
# The flag stored under the key: -1 when absent, else 0 or 1.
@inline function getflag(e, t::Val, k::UInt64, h::UInt64)::Int
    entries = table(e, t).entries
    mask = length(entries) - 1
    i = (h & mask) % Int + 1
    while true
        x = @inbounds entries[i]
        if vacant(x)
            return -1
        elseif matches(x, k)
            return Int(x.bits >> 63)
        end
        i = (i & mask) + 1
    end
    return
end
function putflag!(e, t::Val, k::UInt64, h::UInt64, r::Bool)
    if memoput!(table(e, t), k, h, r)
        growtable!(e, t)
    end
    return nothing
end

# Keys.
function nodeword(a::Int32, b::Int32)
    return UInt64(reinterpret(UInt32, a)) << 32 | UInt64(reinterpret(UInt32, b))
end
# An expression evaluated or inferred in an interned environment.
EnvKey(id::Int32, s::Int32, env::Env)::Key = (nodeword(id, s), word(env) % UInt32)
ClosedKey(id::Int32, s::Int32)::Key = (nodeword(id, s), UInt32(0))
# A pair of values, ordered as given.
PairKey(a::Value, b::Value)::UInt64 = nodeword(ordinal(a), ordinal(b))
# An environment restricted to the slots named by a mask.
TrimKey(env::Env, mask::UInt64)::Key = (mask, word(env) % UInt32)
# A projection out of a value.
ProjKey(source::Value, name::Int32, index::Int32)::Key = (nodeword(name, index), word(source) % UInt32)
# A computation rule of a recursor for a constructor at universe arguments.
RuleKey(rec::Int32, ctor::Int32, levels::Int32)::Key = (nodeword(rec, ctor), reinterpret(UInt32, levels))
# Rotate the depth away from the domain seed to keep adjacent handles distinct in the hash.
LocalKey(depth::Int, dom::Value)::Key = (bitrotate(UInt64(depth), 32), word(dom) % UInt32)

# Interned neutral spines, probed without building the argument vector.
# Each nonzero slot packs the hash in the low half and the app handle above it.
mutable struct SpineTable
    slots::Memory{UInt64}
    mask::Int
    count::Int
    base::Int
    const space::Space
end
function SpineTable(n::Int = 1 << 14)
    return SpineTable(zeromemory(UInt64, n), n - 1, 0, n, Space())
end
function clear!(t::SpineTable)
    if t.count == 0
        return
    end
    zerofill!(t.slots)
    return t.count = 0
end
# As `recycle!` for a `Memo`.
function recycle!(t::SpineTable)
    n = max(t.base, pow2ceil(4t.count))
    if !(n < length(t.slots))
        return clear!(t)
    end
    t.slots = vacated(t.space, t.slots, n)
    t.mask = n - 1
    t.count = 0
    return nothing
end
