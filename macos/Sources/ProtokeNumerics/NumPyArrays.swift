import Foundation

// NumPy's reductions and interpolation, in the order it adds in, so that
// measurements made here and there differ by rounding at most.

/// `numpy.sum` of adjacent doubles: pairwise, eight at a time.
package func pairwiseSum(_ values: UnsafeBufferPointer<Double>) -> Double {
    let n = values.count
    if n < 8 { return values.reduce(0, +) }
    if n <= 128 {
        var r = (values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7])
        var i = 8
        while i < n - n % 8 {
            r.0 += values[i]; r.1 += values[i + 1]; r.2 += values[i + 2]; r.3 += values[i + 3]
            r.4 += values[i + 4]; r.5 += values[i + 5]; r.6 += values[i + 6]; r.7 += values[i + 7]
            i += 8
        }
        var total = ((r.0 + r.1) + (r.2 + r.3)) + ((r.4 + r.5) + (r.6 + r.7))
        while i < n { total += values[i]; i += 1 }
        return total
    }
    let half = n / 2 - (n / 2) % 8
    return pairwiseSum(.init(rebasing: values[..<half])) + pairwiseSum(.init(rebasing: values[half...]))
}

package func pairwiseSum(_ values: ArraySlice<Double>) -> Double { values.withUnsafeBufferPointer { pairwiseSum($0) } }
package func pairwiseSum(_ values: [Double]) -> Double { values.withUnsafeBufferPointer { pairwiseSum($0) } }
/// NaN for no values, as in NumPy.
package func mean(_ values: ArraySlice<Double>) -> Double { pairwiseSum(values) / Double(values.count) }
package func mean(_ values: [Double]) -> Double { mean(values[...]) }
package func standardDeviation(_ values: [Double]) -> Double {
    let centre = mean(values)
    return mean(values.map { ($0 - centre) * ($0 - centre) }).squareRoot()
}

/// `numpy.percentile` (0...100) with its linear rule, of values that are already sorted.
package func percentile(sorted values: [Double], _ percent: Double) -> Double {
    let place = Double(values.count - 1) * (percent / 100), low = Int(place.rounded(.down)), high = min(low + 1, values.count - 1)
    let t = place - Double(low), a = values[low], b = values[high], width = b - a
    return t >= 0.5 ? b - width * (1 - t) : a + width * t
}
package func percentile(_ values: [Double], _ percent: Double) -> Double { percentile(sorted: values.sorted(), percent) }

/// `numpy.round(x, digits)`: scaled, rounded to even and scaled back.
package func npRound(_ x: Double, _ digits: Int) -> Double {
    let scale = pow(10, Double(digits))
    return (x * scale).rounded(.toNearestOrEven) / scale
}

/// `numpy.interp` over rising places. Its arm64 build fuses the last step.
package func interpolate(_ x: [Double], _ places: [Double], _ values: [Double], left: Double? = nil, right: Double? = nil) -> [Double] {
    guard let first = places.first, let last = places.last else { return x.map { _ in .nan } }
    var j = 0
    return x.map { x in
        if x < first { return left ?? values[0] }
        if x > last { return right ?? values[values.count - 1] }
        if places[j] > x { j = 0 }
        while j < places.count - 1, places[j + 1] <= x { j += 1 }
        if j == places.count - 1 || places[j] == x { return values[j] }
        return values[j].addingProduct((values[j + 1] - values[j]) / (places[j + 1] - places[j]), x - places[j])
    }
}

/// `numpy.hanning(size)`.
package func hanning(_ size: Int) -> [Double] {
    (0..<size).map { (index: Int) -> Double in
        let angle: Double = Double.pi * Double(1 - size + 2 * index) / Double(size - 1)
        return 0.5 + 0.5 * cos(angle)
    }
}

/// `numpy.linspace(from, to, count)`.
package func linspace(_ from: Double, _ to: Double, _ count: Int) -> [Double] {
    guard count > 1 else { return count == 1 ? [from] : [] }
    let step = (to - from) / Double(count - 1)
    return (0..<count).map { $0 == count - 1 ? to : from + Double($0) * step }
}

/// A complex radix-2 transform in place, without allocating.
package final class FourierTransform: @unchecked Sendable {
    package let size: Int
    private let order: [Int], cosines, sines: [Double]

    package init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0)
        self.size = size
        let bits = size.trailingZeroBitCount
        order = (0..<size).map { i in (0..<bits).reduce(0) { $0 | ((i >> $1) & 1) << (bits - 1 - $1) } }
        cosines = (0..<size / 2).map { cos(2 * .pi * Double($0) / Double(size)) }
        sines = (0..<size / 2).map { -sin(2 * .pi * Double($0) / Double(size)) }
    }

    package func forward(_ real: UnsafeMutablePointer<Double>, _ imaginary: UnsafeMutablePointer<Double>) {
        order.withUnsafeBufferPointer { order in
            for i in 0..<size where order[i] > i { swap(&real[i], &real[order[i]]); swap(&imaginary[i], &imaginary[order[i]]) }
        }
        cosines.withUnsafeBufferPointer { cosines in
            sines.withUnsafeBufferPointer { sines in
                var width = 2
                while width <= size {
                    let half = width / 2, stride = size / width
                    var start = 0
                    while start < size {
                        for k in 0..<half {
                            let c = cosines[k * stride], s = sines[k * stride], a = start + k, b = a + half
                            let x = real[b] * c - imaginary[b] * s, y = real[b] * s + imaginary[b] * c
                            real[b] = real[a] - x; imaginary[b] = imaginary[a] - y
                            real[a] += x; imaginary[a] += y
                        }
                        start += width
                    }
                    width *= 2
                }
            }
        }
    }

    /// The spectra of two real signals that were transformed as one: `body(bin, first, second)`, squared magnitudes.
    package func powers(_ real: UnsafeMutablePointer<Double>, _ imaginary: UnsafeMutablePointer<Double>, _ body: (Int, Double, Double) -> Void) {
        for i in 0...size / 2 {
            let j = (size - i) & (size - 1)
            let ar = (real[i] + real[j]) / 2, ai = (imaginary[i] - imaginary[j]) / 2
            let br = (imaginary[i] + imaginary[j]) / 2, bi = (real[j] - real[i]) / 2
            body(i, ar * ar + ai * ai, br * br + bi * bi)
        }
    }
}
