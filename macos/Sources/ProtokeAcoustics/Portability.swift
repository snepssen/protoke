import Foundation
import ProtokeProject

#if !canImport(CryptoKit)
/// CryptoKit's names over the portable checksum.
struct SHA256 {
    typealias Digest = String
    private var sum = PortableSHA256()

    mutating func update(data: Data) { sum.update(data) }
    func finalize() -> Digest { var sum = sum; return sum.hex() }
    static func hash(data: Data) -> Digest {
        var sum = SHA256()
        sum.update(data: data)
        return sum.finalize()
    }
}
#endif

#if !canImport(ObjectiveC)
func autoreleasepool<Result>(_ body: () throws -> Result) rethrows -> Result { try body() }
#endif

/// Saved posteriors are 16-bit floats, which Swift does not have on Intel Macs.
enum HalfFloat {
    static func bits(_ value: Float) -> UInt16 {
        #if os(macOS) && arch(x86_64)
        return convert(value)
        #else
        return Float16(value).bitPattern
        #endif
    }

    static func value(_ bits: UInt16) -> Float {
        #if os(macOS) && arch(x86_64)
        return widen(bits)
        #else
        return Float(Float16(bitPattern: bits))
        #endif
    }

    /// Rounds to the nearest 16-bit float, halves to even.
    static func convert(_ value: Float) -> UInt16 {
        let sign = UInt16(truncatingIfNeeded: value.bitPattern >> 16) & 0x8000, size = value.magnitude
        if size.isNaN { return sign | 0x7E00 | UInt16(truncatingIfNeeded: value.bitPattern >> 13) & 0x3FF }
        if size >= 65_520 { return sign | 0x7C00 }
        // Below the smallest normal value every step is the same size.
        if size < 0x1p-14 { return sign | UInt16((size * 0x1p24).rounded(.toNearestOrEven)) }
        let exponent = size.exponent, steps = UInt16((size.significand * 1024).rounded(.toNearestOrEven))
        return sign | (UInt16(exponent + 15) << 10) &+ (steps - 1024)
    }

    static func widen(_ bits: UInt16) -> Float {
        let sign: Float = bits & 0x8000 == 0 ? 1 : -1, exponent = Int(bits >> 10 & 31), steps = Float(bits & 0x3FF)
        if exponent == 31 { return steps == 0 ? sign * .infinity : .nan }
        if exponent == 0 { return sign * steps * 0x1p-24 }
        return sign * Float(sign: .plus, exponent: exponent - 15, significand: 1 + steps / 1024)
    }
}
