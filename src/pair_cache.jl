# A residual test compares two captures. Never persist semantic handles:
# their numbering is recycled between declarations.
struct CaptureTest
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
    code::Vector{CaptureTest}
end
TypePairs() = TypePairs(fill(PairEntry(0, PAIR_COLD), PAIR_SLOTS), Vector{CaptureTest}(undef, PAIR_SLOTS * PAIR_TESTS))
