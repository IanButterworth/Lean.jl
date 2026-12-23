# A residual test compares two captures or universe expressions. Never persist semantic handles:
# their numbering is recycled between declarations.
@enum PairOp::UInt8 SlotEq LevelEq LevelsEq
struct PairTest
    op::PairOp
    left::Int32
    right::Int32
end

const PAIR_SLOTS = 8192
const PAIR_TESTS = 8
const PAIR_COLD = Int8(-2)
const PAIR_UNKNOWN = Int8(-1)

struct PairEntry
    key::UInt64
    count::Int8
end

struct TypePairs
    entries::Vector{PairEntry}
    code::Vector{PairTest}
end
TypePairs() = TypePairs(fill(PairEntry(0, PAIR_COLD), PAIR_SLOTS), Vector{PairTest}(undef, PAIR_SLOTS * PAIR_TESTS))

# The type of an application is normally a file node in a scope. A zero node
# identifies a computed type. For a nonzero node, value is either NONE or
# a pending slot zero. A syntactic Pi always has its full environment.
struct TypeClosure
    id::Int32
    env::Env
    sub::Int32
    value::Value
end

TypeClosure(v::Value) = TypeClosure(0, EMPTY, 0, v)
TypeClosure(i::Int32, env::Env, sub::Int32) = TypeClosure(i, env, sub, NONE)

struct CheckedClosure
    key::UInt64
    env::Env
    result::TypeClosure
end
const EMPTY_CHECKED = CheckedClosure(0, EMPTY, TypeClosure(NONE))
