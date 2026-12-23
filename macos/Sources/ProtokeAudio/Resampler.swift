import Foundation

/// A polyphase windowed-sinc rate converter: 32 taps (scaled up when
/// lowering the rate), 97% cutoff, Kaiser window with beta 9, one filter per
/// output phase, and both ends of the signal mirrored. These are the settings
/// of the FFmpeg conversion the timing work was qualified on.
struct Resampler {
    static let taps = 32.0, cutoff = 0.97, beta = 9.0, largestPhaseCount = 1024

    let phases: Int, step: Int, length: Int, stride: Int
    /// `phases` filters of `stride` values; those past `length` are zero.
    let filters: [Double]

    init?(from input: Int, to output: Int) {
        func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
        guard input > 0, output > 0 else { return nil }
        let common = divisor(input, output)
        phases = output / common
        step = input / common
        guard phases <= Self.largestPhaseCount else { return nil }
        let factor = min(Double(output) * Self.cutoff / Double(input), 1)
        length = (Int((Self.taps / factor).rounded(.up)) + 1) / 2 * 2
        stride = (length + 7) / 8 * 8
        let centre = (length - 1) / 2
        var filters = [Double](repeating: 0, count: phases * stride), total = 0.0
        for phase in 0..<phases {
            for tap in 0..<length {
                let x = Double.pi * (Double(tap - centre) - Double(phase) / Double(phases)) * factor
                let w = 2 * x / (factor * Double(length) * Double.pi)
                let y = (x == 0 ? 1 : sin(x) / x) * Self.bessel(Self.beta * max(1 - w * w, 0).squareRoot())
                filters[phase * stride + tap] = y
                if phase == 0 { total += y }
            }
        }
        self.filters = filters.map { $0 / total }
    }

    /// The zeroth-order modified Bessel function of the first kind.
    static func bessel(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0, k = 1.0
        while term > sum * 1e-18 {
            term *= (x / (2 * k)) * (x / (2 * k))
            sum += term
            k += 1
        }
        return sum
    }

    /// The signal with both ends mirrored, and where its first sample is.
    private func padded(_ signal: [Float]) -> (values: [Float], origin: Int) {
        let count = signal.count, before = length, after = length + stride
        var values = [Float](repeating: 0, count: before + count + after)
        values.replaceSubrange(before..<before + count, with: signal)
        for n in 1...before where n < count { values[before - n] = signal[n] }
        for n in 0..<min((min(count, length) + 1) / 2, after) { values[before + count + n] = signal[count - 1 - n] }
        return (values, before)
    }

    private func outputCount(_ count: Int) -> Int { (count * phases + step - 1) / step }

    func floats(_ signal: [Float]) -> [Float] {
        guard !signal.isEmpty else { return [] }
        let (values, origin) = padded(signal), bank = filters.map { Float($0) }, centre = (length - 1) / 2
        return values.withUnsafeBufferPointer { values in
            bank.withUnsafeBufferPointer { bank in
                (0..<outputCount(signal.count)).map { index in
                    let position = index * step, source = origin - centre + position / phases
                    let filter = (position % phases) * stride
                    // Eights in four lanes, then the rest one by one: the order
                    // fixes the last digit of every sample.
                    let whole = length / 8 * 8
                    var sum = SIMD4<Float>.zero
                    for tap in Swift.stride(from: 0, to: whole, by: 4) {
                        let a = SIMD4(values[source + tap], values[source + tap + 1], values[source + tap + 2], values[source + tap + 3])
                        let b = SIMD4(bank[filter + tap], bank[filter + tap + 1], bank[filter + tap + 2], bank[filter + tap + 3])
                        sum.addProduct(a, b)
                    }
                    var total = (sum[0] + sum[1]) + (sum[2] + sum[3])
                    for tap in whole..<length { total.addProduct(values[source + tap], bank[filter + tap]) }
                    return total
                }
            }
        }
    }
}
