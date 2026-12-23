import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// CPython's `random.Random`: MT19937 with Python's seeding. Only the
/// operations the director uses are provided.
package struct PythonRandom {
    private var mt = [UInt32](repeating: 0, count: 624)
    private var index = 624

    /// `random.Random(text)`: version 2 seeding hashes the UTF-8 bytes with
    /// SHA-512, appends the digest, and seeds with that big-endian integer.
    package init(seed text: String) {
        let bytes = Array(text.utf8) + SHA512.digest(Array(text.utf8))
        self.init(bigEndian: bytes)
    }

    /// `random.Random(n)` for a non-negative integer.
    package init(seed value: UInt64) {
        var bytes: [UInt8] = []
        var v = value
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        self.init(bigEndian: bytes)
    }

    private init(bigEndian bytes: [UInt8]) {
        // init_by_array takes 32-bit words, least significant first, of the
        // integer's bit length (one zero word for zero).
        let little = Array(bytes.reversed())
        var bits = 0
        if let top = little.lastIndex(where: { $0 != 0 }) {
            bits = top * 8 + (8 - little[top].leadingZeroBitCount)
        }
        let used = bits == 0 ? 1 : (bits - 1) / 32 + 1
        var key = [UInt32](repeating: 0, count: used)
        for (i, byte) in little.enumerated() where i / 4 < used {
            key[i / 4] |= UInt32(byte) << (8 * UInt32(i % 4))
        }
        initGenrand(19_650_218)
        var i = 1, j = 0
        var k = max(624, key.count)
        while k > 0 {
            mt[i] = (mt[i] ^ ((mt[i - 1] ^ (mt[i - 1] >> 30)) &* 1_664_525)) &+ key[j] &+ UInt32(j)
            i += 1; j += 1
            if i >= 624 { mt[0] = mt[623]; i = 1 }
            if j >= key.count { j = 0 }
            k -= 1
        }
        k = 623
        while k > 0 {
            mt[i] = (mt[i] ^ ((mt[i - 1] ^ (mt[i - 1] >> 30)) &* 1_566_083_941)) &- UInt32(i)
            i += 1
            if i >= 624 { mt[0] = mt[623]; i = 1 }
            k -= 1
        }
        mt[0] = 0x8000_0000
        index = 624
    }

    private mutating func initGenrand(_ s: UInt32) {
        mt[0] = s
        for i in 1..<624 {
            mt[i] = 1_812_433_253 &* (mt[i - 1] ^ (mt[i - 1] >> 30)) &+ UInt32(i)
        }
        index = 624
    }

    package mutating func uint32() -> UInt32 {
        if index >= 624 {
            for i in 0..<624 {
                let y = (mt[i] & 0x8000_0000) | (mt[(i + 1) % 624] & 0x7FFF_FFFF)
                mt[i] = mt[(i + 397) % 624] ^ (y >> 1) ^ (y & 1 == 0 ? 0 : 0x9908_B0DF)
            }
            index = 0
        }
        var y = mt[index]
        index += 1
        y ^= y >> 11
        y ^= (y << 7) & 0x9D2C_5680
        y ^= (y << 15) & 0xEFC6_0000
        y ^= y >> 18
        return y
    }

    /// `getrandbits(k)` for 1 ≤ k ≤ 32.
    package mutating func bits(_ k: Int) -> UInt32 { uint32() >> UInt32(32 - k) }

    /// `randrange(n)` for n ≥ 1: rejection sampling on `n.bit_length()` bits.
    package mutating func randrange(_ n: Int) -> Int {
        precondition(n >= 1 && n <= Int(UInt32.max))
        let k = Int.bitWidth - n.leadingZeroBitCount
        var r = Int(bits(k))
        while r >= n { r = Int(bits(k)) }
        return r
    }

    /// `random()`: 53-bit float.
    package mutating func random() -> Double {
        let a = Double(uint32() >> 5), b = Double(uint32() >> 6)
        return (a * 67_108_864.0 + b) * (1.0 / 9_007_199_254_740_992.0)
    }
}

/// SHA-512, used only to seed `PythonRandom` from text (portable, no CryptoKit).
package enum SHA512 {
    private static let k: [UInt64] = [
        0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc, 0x3956c25bf348b538,
        0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118, 0xd807aa98a3030242, 0x12835b0145706fbe,
        0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2, 0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235,
        0xc19bf174cf692694, 0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
        0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5, 0x983e5152ee66dfab,
        0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4, 0xc6e00bf33da88fc2, 0xd5a79147930aa725,
        0x06ca6351e003826f, 0x142929670a0e6e70, 0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed,
        0x53380d139d95b3df, 0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
        0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30, 0xd192e819d6ef5218,
        0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8, 0x19a4c116b8d2d0c8, 0x1e376c085141ab53,
        0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8, 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373,
        0x682e6ff3d6b2b8a3, 0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
        0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b, 0xca273eceea26619c,
        0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178, 0x06f067aa72176fba, 0x0a637dc5a2c898a6,
        0x113f9804bef90dae, 0x1b710b35131c471b, 0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc,
        0x431d67c49c100d4c, 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
    ]

    package static func digest(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt64] = [0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
                           0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179]
        var data = message
        data.append(0x80)
        while data.count % 128 != 112 { data.append(0) }
        data += [UInt8](repeating: 0, count: 8)
        let bits = UInt64(message.count) &* 8
        for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift))) }
        func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 { x >> n | x << (64 - n) }
        var w = [UInt64](repeating: 0, count: 80)
        for block in stride(from: 0, to: data.count, by: 128) {
            for i in 0..<16 {
                var v: UInt64 = 0
                for b in 0..<8 { v = v << 8 | UInt64(data[block + i * 8 + b]) }
                w[i] = v
            }
            for i in 16..<80 {
                let s0 = rotr(w[i - 15], 1) ^ rotr(w[i - 15], 8) ^ (w[i - 15] >> 7)
                let s1 = rotr(w[i - 2], 19) ^ rotr(w[i - 2], 61) ^ (w[i - 2] >> 6)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<80 {
                let t1 = hh &+ (rotr(e, 14) ^ rotr(e, 18) ^ rotr(e, 41)) &+ (e & f ^ ~e & g) &+ k[i] &+ w[i]
                let t2 = (rotr(a, 28) ^ rotr(a, 34) ^ rotr(a, 39)) &+ (a & b ^ a & c ^ b & c)
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        return h.flatMap { word in (0..<8).reversed().map { UInt8(truncatingIfNeeded: word >> UInt64($0 * 8)) } }
    }
}

/// Python's `round(x, n)`: the correctly rounded decimal, ties to even on the
/// exact binary value (the C library formats the same way).
package func pyRound(_ x: Double, _ digits: Int) -> Double {
    guard x.isFinite else { return x }
    let text = String(format: "%.\(digits)f", x)
    let value = Double(text)!
    return value == 0 && x.sign == .minus ? -0.0 : value
}

/// Python's `round(x)`: an int, ties to even.
package func pyRoundInt(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }

/// numpy's median of finite values: the middle value, or the mean of the two.
package func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    let n = sorted.count
    return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
}

/// Python's `sum` of floats, which carries a Neumaier compensation term (3.12+).
package func pySum(_ values: some Sequence<Double>) -> Double {
    var total = 0.0, compensation = 0.0
    for x in values {
        let t = total + x
        compensation += abs(total) >= abs(x) ? (total - t) + x : (x - t) + total
        total = t
    }
    return compensation != 0 && compensation.isFinite ? total + compensation : total
}

/// One output of numpy's convolution. Kernels of up to 11 taps run its unrolled
/// loop, which arm64 builds fuse; longer ones use the BLAS it links (Accelerate).
package func dot(_ a: UnsafePointer<Double>, _ b: UnsafePointer<Double>, _ count: Int) -> Double {
    if count <= 11 {
        var total = 0.0
        for i in 0..<count { total.addProduct(a[i], b[i]) }
        return total
    }
    #if canImport(Accelerate)
    return cblas_ddot(Int32(count), a, 1, b, 1)
    #else
    var total = 0.0
    for i in 0..<count { total += a[i] * b[i] }
    return total
    #endif
}

/// Python's `x ** y`: the C library's `pow`. Kept out of line, because the
/// optimiser turns a visible `pow(x, 2)` into `x * x`, which can round differently.
@inline(never) @_optimize(none)
package func power(_ x: Double, _ y: Double) -> Double { pow(x, y) }
