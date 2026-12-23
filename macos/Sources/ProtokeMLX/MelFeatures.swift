import Foundation
import MLX

/// The log-mel features `parakeet_mlx` gives its model. They differ from
/// NeMo's (window placed at the start of the frame, magnitude as the sum of
/// the parts), and the words depend on them, so its steps are kept.
struct MelFeatures {
    static let sampleRate = 16_000, hop = 160
    private static let size = 512, window = 400

    private let taper: MLXArray, filters: MLXArray

    init(bins: Int) {
        // NumPy's hanning(401) without its last value, then zeros to the frame's end.
        let taper = (0..<Self.size).map { index -> Float in
            index < Self.window ? Float(0.5 + 0.5 * cos(.pi * Double(2 * index - Self.window) / Double(Self.window))) : 0
        }
        self.taper = MLXArray(taper)
        filters = MLXArray(Self.slaneyFilters(bins: bins), [bins, Self.size / 2 + 1])
    }

    /// `[1, frames, bins]`, or nil when the sound is shorter than one frame.
    func features(_ samples: ArraySlice<Float>) -> MLXArray? {
        let count = samples.count, half = Self.size / 2
        guard count > half else { return nil }
        let sound = MLXArray(Array(samples))
        let x = concatenated([sound[0..<1], sound[1...] - Float(0.97) * sound[..<(count - 1)]], axis: 0)
        let first = Array((1...half).reversed()), last = Array(((count - half - 1)..<(count - 1)).reversed())
        let padded = concatenated([x[MLXArray(first)], x, x[MLXArray(last)]], axis: 0)
        let frames = (padded.size - Self.size + Self.hop) / Self.hop
        let spectrum = MLXFFT.rfft(asStrided(padded, [frames, Self.size], strides: [Self.hop, 1]) * taper)
        let parts = abs(spectrum.view(dtype: .float32))
        let magnitude = parts[.ellipsis, .stride(by: 2)] + parts[.ellipsis, .stride(from: 1, by: 2)]
        let mel = log(matmul(filters, pow(magnitude, Float(2)).T) + Float(1e-5))
        let mean = MLX.mean(mel, axis: 1, keepDims: true), deviation = std(mel, axis: 1, keepDims: true)
        return ((mel - mean) / (deviation + Float(1e-5))).T.expandedDimensions(axis: 0)
    }

    /// librosa's Slaney filterbank: triangles rounded to single precision, then scaled.
    static func slaneyFilters(bins: Int) -> [Float] {
        let step = 200.0 / 3, knee = 1000.0, kneeMel = knee / step, slope = Foundation.log(6.4) / 27, top = Double(sampleRate) / 2
        let topMel = kneeMel + Foundation.log(top / knee) / slope, spacing = topMel / Double(bins + 1)
        let edges = (0..<bins + 2).map { index -> Double in
            let mel = index == bins + 1 ? topMel : Double(index) * spacing
            return mel >= kneeMel ? knee * Foundation.exp(slope * (mel - kneeMel)) : step * mel
        }
        return (0..<bins).flatMap { bin -> [Float] in
            let (low, centre, high) = (edges[bin], edges[bin + 1], edges[bin + 2])
            return (0...size / 2).map { index in
                let hertz = Double(index) * Double(sampleRate) / Double(size)
                let triangle = Float(max(0, min(-(low - hertz) / (centre - low), (high - hertz) / (high - centre))))
                return Float(Double(triangle) * (2 / (high - low)))
            }
        }
    }
}
