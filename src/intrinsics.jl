# Hardware CRC instructions use the raw running state. Julia's CRC32C
# routine complements it at both ends. Feed the low byte first on all CPUs.
# Keep the fallback out of the small hash functions that inline crcstep.
@noinline portablecrc(h, x) = ~Base._crc32c(htol(x), ~h)

@static if isdefined(Base, Symbol("@cpu_supports"))
    @inline function crcstep(h::UInt32, x::UInt32)::UInt32
        if Base.@cpu_supports x86_64 crc32
            return ccall("llvm.x86.sse42.crc32.32.32", llvmcall, UInt32, (UInt32, UInt32), h, x)
        elseif Base.@cpu_supports aarch64 crc
            return ccall("llvm.aarch64.crc32cw", llvmcall, UInt32, (UInt32, UInt32), h, x)
        end
        return portablecrc(h, x)
    end
    @inline function crcstep(h::UInt32, x::UInt64)::UInt32
        if Base.@cpu_supports x86_64 crc32
            return ccall("llvm.x86.sse42.crc32.64.64", llvmcall, UInt64, (UInt64, UInt64), h, x) % UInt32
        elseif Base.@cpu_supports aarch64 crc
            return ccall("llvm.aarch64.crc32cx", llvmcall, UInt32, (UInt32, UInt64), h, x)
        end
        return portablecrc(h, x)
    end
else
    crcstep(h, x) = portablecrc(h, x)
end

# Combine adjacent Int16 lanes as scale * high + low.
@static if Sys.ARCH === :x86_64 && isdefined(Base, Symbol("@cpu_supports"))
    @inline function decimalgroups(pairs, scale)
        weights = ntuple(i -> VecElement(Int16(isodd(i) ? scale : 1)), Val(8))
        return ccall(
            "llvm.x86.sse2.pmadd.wd", llvmcall, NTuple{4, VecElement{Int32}},
            (NTuple{8, VecElement{Int16}}, NTuple{8, VecElement{Int16}}), pairs, weights,
        )
    end

    # Each word contains eight zero-padded decimal digits in byte order.
    # Groups of four are at most 9999, so the signed pack never saturates.
    @inline function decimalpair(x::UInt64, y::UInt64)
        if !(Base.@cpu_supports x86_64 ssse3)
            return scalardigits(x), scalardigits(y)
        end
        bytes = reinterpret(NTuple{16, VecElement{UInt8}}, (x, y))
        tens = ntuple(i -> VecElement(Int8(isodd(i) ? 10 : 1)), Val(16))
        pairs = ccall(
            "llvm.x86.ssse3.pmadd.ub.sw.128", llvmcall, NTuple{8, VecElement{Int16}},
            (NTuple{16, VecElement{UInt8}}, NTuple{16, VecElement{Int8}}), bytes, tens,
        )
        groups = decimalgroups(pairs, 100)
        packed = ccall(
            "llvm.x86.sse2.packssdw.128", llvmcall, NTuple{8, VecElement{Int16}},
            (NTuple{4, VecElement{Int32}}, NTuple{4, VecElement{Int32}}), groups, groups,
        )
        ids = decimalgroups(packed, 10000)
        return Int(ids[1].value), Int(ids[2].value)
    end
else
    decimalpair(x, y) = (scalardigits(x), scalardigits(y))
end
