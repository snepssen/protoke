import Foundation

/// `numpy.random.default_rng(seed)`: PCG64 seeded through `SeedSequence`.
package struct NumPyRandom {
    private var high = UInt64(0), low = UInt64(0), stepHigh = UInt64(0), stepLow = UInt64(0)
    private var half: UInt32?

    package init(seed: UInt64) {
        // SeedSequence: a pool of four words, mixed and drawn from.
        var words = [UInt32(truncatingIfNeeded: seed)]
        if seed >> 32 != 0 { words.append(UInt32(seed >> 32)) }
        var hash: UInt32 = 0x43b0d7e5
        func mixed(_ value: UInt32) -> UInt32 {
            var v = value ^ hash
            hash = hash &* 0x931e8875
            v = v &* hash
            return v ^ v >> 16
        }
        func joined(_ x: UInt32, _ y: UInt32) -> UInt32 {
            let v = x &* 0xca01f9dd &- y &* 0x4973f715
            return v ^ v >> 16
        }
        var pool = (0..<4).map { mixed($0 < words.count ? words[$0] : 0) }
        for source in 0..<4 { for target in 0..<4 where source != target { pool[target] = joined(pool[target], mixed(pool[source])) } }
        hash = 0x8b51f9dd
        let state = (0..<8).map { i -> UInt64 in
            var v = pool[i % 4] ^ hash
            hash = hash &* 0x58f38ded
            v = v &* hash
            return UInt64(v ^ v >> 16)
        }
        func word(_ i: Int) -> UInt64 { state[2 * i] | state[2 * i + 1] << 32 }
        (stepHigh, stepLow) = (word(2) << 1 | word(3) >> 63, word(3) << 1 | 1)
        step()
        let (sum, carry) = low.addingReportingOverflow(word(1))
        low = sum
        high = high &+ word(0) &+ (carry ? 1 : 0)
        step()
    }

    private mutating func step() {
        let factor: (UInt64, UInt64) = (2_549_297_995_355_413_924, 4_865_540_595_714_422_341)
        let product = low.multipliedFullWidth(by: factor.1)
        let top = product.high &+ high &* factor.1 &+ low &* factor.0
        let (sum, carry) = product.low.addingReportingOverflow(stepLow)
        (high, low) = (top &+ stepHigh &+ (carry ? 1 : 0), sum)
    }

    package mutating func uint64() -> UInt64 {
        step()
        let value = high ^ low, turn = high >> 58
        return value >> turn | value << ((64 - turn) & 63)
    }

    private mutating func uint32() -> UInt32 {
        if let value = half { half = nil; return value }
        let value = uint64()
        half = UInt32(value >> 32)
        return UInt32(truncatingIfNeeded: value)
    }

    package mutating func random() -> Double { Double(uint64() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
    package mutating func uniform(_ low: Double, _ high: Double) -> Double { low + (high - low) * random() }
    /// `choice` between two values.
    package mutating func either(_ a: Double, _ b: Double) -> Double { uint32() >> 31 == 0 ? a : b }

    /// `integers(0, last, endpoint=True)` as `choice` and `shuffle` draw it, for ranges below 2^32.
    private mutating func upTo(_ last: Int) -> Int {
        if last == 0 { return 0 }
        let count = UInt32(last) + 1
        var product = UInt64(uint32()) * UInt64(count)
        if UInt32(truncatingIfNeeded: product) < count {
            let threshold = (UInt32.max - UInt32(last)) % count
            while UInt32(truncatingIfNeeded: product) < threshold { product = UInt64(uint32()) * UInt64(count) }
        }
        return Int(product >> 32)
    }

    private mutating func shuffle(_ values: inout [Int], from first: Int) {
        for i in stride(from: values.count - 1, through: first, by: -1) { values.swapAt(i, upTo(i)) }
    }

    /// `choice(count, size, replace=False)`.
    package mutating func choice(_ count: Int, _ size: Int) -> [Int] {
        precondition(size <= count && count < 1 << 32)
        if count > 10_000, size > count / 50 {
            var all = Array(0..<count)
            shuffle(&all, from: max(count - size, 1))
            return Array(all[(count - size)...])
        }
        // Floyd's algorithm.
        var taken = Set<Int>(), picked: [Int] = []
        for j in count - size..<count {
            let value = upTo(j), own = taken.contains(value) ? j : value
            taken.insert(own)
            picked.append(own)
        }
        shuffle(&picked, from: 1)
        return picked
    }

    private static let edge = 3.6541528853610087963519472518
    /// The ziggurat's 256 layers of equal area.
    private static let layers: (k: [UInt64], w: [Double], f: [Double]) = {
        let m = 4_503_599_627_370_496.0, area = edge * exp(-0.5 * edge * edge) + (Double.pi / 2).squareRoot() * erfc(edge / 2.0.squareRoot())
        var k = [UInt64](repeating: 0, count: 256), w = [Double](repeating: 0, count: 256), f = w
        var x = edge, previous = edge
        let base = area / exp(-0.5 * x * x)
        (k[0], w[0], f[0]) = (UInt64(x / base * m), base / m, 1)
        (w[255], f[255]) = (x / m, exp(-0.5 * x * x))
        for i in stride(from: 254, through: 1, by: -1) {
            x = (-2 * log(area / x + exp(-0.5 * x * x))).squareRoot()
            k[i + 1] = UInt64(x / previous * m)
            previous = x
            (w[i], f[i]) = (x / m, exp(-0.5 * x * x))
        }
        return (k, w, f)
    }()

    package mutating func normal() -> Double {
        let (k, w, f) = Self.layers
        while true {
            var r = uint64()
            let i = Int(r & 0xff)
            r >>= 8
            let size = r >> 1 & 0x000f_ffff_ffff_ffff
            let x = (r & 1 == 1 ? -1 : 1) * Double(size) * w[i]
            if size < k[i] { return x }
            if i == 0 {
                while true {
                    let xx = -(1 / Self.edge) * log1p(-random()), yy = -log1p(-random())
                    if yy + yy > xx * xx { return size >> 8 & 1 == 1 ? -(Self.edge + xx) : Self.edge + xx }
                }
            }
            if (f[i - 1] - f[i]) * random() + f[i] < exp(-0.5 * x * x) { return x }
        }
    }
}
