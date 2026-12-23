import Foundation

/// A real signal's spectrum: an in-place radix-2 transform.
package struct RealTransform: Sendable {
    package let size: Int
    private let reversed: [Int], cosines: [Double], sines: [Double]

    package init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0)
        self.size = size
        let bits = size.trailingZeroBitCount
        reversed = (0..<size).map { index in (0..<bits).reduce(0) { $0 | ((index >> $1) & 1) << (bits - 1 - $1) } }
        cosines = (0..<size / 2).map { cos(-2 * .pi * Double($0) / Double(size)) }
        sines = (0..<size / 2).map { sin(-2 * .pi * Double($0) / Double(size)) }
    }

    package func magnitudes(_ signal: inout [Double], _ body: (Int, Double) -> Void) {
        visit(signal) { body($0, ($1 * $1 + $2 * $2).squareRoot()) }
    }

    /// The squared magnitudes from zero to half the sampling rate.
    package func power(_ signal: [Double]) -> [Double] {
        var power = [Double](repeating: 0, count: size / 2 + 1)
        visit(signal) { power[$0] = $1 * $1 + $2 * $2 }
        return power
    }

    private func visit(_ signal: [Double], _ body: (Int, Double, Double) -> Void) {
        var real = [Double](unsafeUninitializedCapacity: size) { buffer, count in
            for i in 0..<size { buffer.initializeElement(at: i, to: signal[reversed[i]]) }
            count = size
        }
        var imaginary = [Double](repeating: 0, count: size)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var length = 2
                while length <= size {
                    let half = length / 2, stride = size / length
                    for start in Swift.stride(from: 0, to: size, by: length) {
                        for k in 0..<half {
                            let c = cosines[k * stride], s = sines[k * stride], a = start + k, b = a + half
                            let x = re[b] * c - im[b] * s, y = re[b] * s + im[b] * c
                            re[b] = re[a] - x; im[b] = im[a] - y
                            re[a] += x; im[a] += y
                        }
                    }
                    length *= 2
                }
                for i in 0...size / 2 { body(i, re[i], im[i]) }
            }
        }
    }
}
