import Foundation
import ProtokeNumerics

/// NeMo's normalised log-mel features at 16 kHz, following onnx-asr's NumPy
/// frontend step by step, single precision where it uses single precision.
struct NemoFeatures {
    static let sampleRate = 16_000, hop = 160
    private static let size = 512, window = 400, preemphasis: Float = 0.97, guardValue = Float(sign: .plus, exponent: -24, significand: 1)

    let bins: Int
    /// Row per bin: the first spectrum index with weight, then the weights.
    private let filters: [(first: Int, weights: [Float])]
    private let taper: [Double]
    private let transform = RealTransform(size: Self.size)

    init(bins: Int) {
        self.bins = bins
        filters = Self.slaneyFilters(bins: bins)
        let pad = (Self.size - Self.window) / 2, last = Double(Self.window - 1)
        let edge = [Double](repeating: 0, count: pad)
        let hann: [Double] = (0..<Self.window).map { (index: Int) -> Double in
            let angle: Double = Double.pi * (2 * Double(index) - last) / last
            return 0.5 + 0.5 * cos(angle)
        }
        taper = edge + hann + edge
    }

    /// `(bins x frames in row order, columns, valid frames)`.
    func features(_ samples: ArraySlice<Float>) -> (values: [Float], columns: Int, frames: Int) {
        let size = Self.size, half = size / 2, count = samples.count
        var padded = [Float](repeating: 0, count: count + size)
        var previous: Float = 0
        for (offset, sample) in samples.enumerated() {
            padded[half + offset] = sample - Self.preemphasis * previous
            previous = sample
        }
        let columns = count / Self.hop + 1, frames = count / Self.hop
        var values = [Float](repeating: 0, count: bins * columns)
        var frame = [Double](repeating: 0, count: size), power = [Float](repeating: 0, count: half + 1)
        for column in 0..<frames {
            let start = column * Self.hop
            for i in 0..<size { frame[i] = Double(padded[start + i]) * taper[i] }
            transform.magnitudes(&frame) { index, magnitude in
                let single = Float(magnitude)
                power[index] = single * single
            }
            for (bin, filter) in filters.enumerated() {
                var sum: Float = 0
                for (offset, weight) in filter.weights.enumerated() { sum += power[filter.first + offset] * weight }
                values[bin * columns + column] = log(sum + Self.guardValue)
            }
        }
        // Frames past the audio stay zero; the statistics cover the rest.
        for bin in 0..<bins {
            let row = bin * columns
            var mean: Float = 0, variance: Float = 0
            for column in 0..<frames { mean += values[row + column] }
            mean /= Float(frames)
            for column in 0..<frames { let d = values[row + column] - mean; variance += d * d }
            let scale = (variance / Float(frames - 1)).squareRoot() + 1e-5
            for column in 0..<frames { values[row + column] = (values[row + column] - mean) / scale }
        }
        return (values, columns, frames)
    }

    /// librosa's mel filterbank (Slaney scale and area normalisation), as NeMo uses it.
    static func slaneyFilters(bins: Int) -> [(first: Int, weights: [Float])] {
        let step = 200.0 / 3, knee = 1000.0, kneeMel = knee / step, slope = log(6.4) / 27
        let top = Double(sampleRate) / 2
        let topMel = kneeMel + log(top / knee) / slope
        let edges = (0..<bins + 2).map { index -> Double in
            let mel = topMel * Double(index) / Double(bins + 1)
            return mel >= kneeMel ? knee * exp(slope * (mel - kneeMel)) : step * mel
        }
        return (0..<bins).map { bin in
            let (low, centre, high) = (edges[bin], edges[bin + 1], edges[bin + 2]), area = 2 / (high - low)
            let weights = (0...size / 2).map { index -> Float in
                let hertz = Double(index) * Double(sampleRate) / Double(size)
                return Float(max(0, min((hertz - low) / (centre - low), (high - hertz) / (high - centre))) * area)
            }
            let first = weights.firstIndex { $0 > 0 } ?? 0, last = weights.lastIndex { $0 > 0 } ?? 0
            return (first, Array(weights[first...last]))
        }
    }
}
