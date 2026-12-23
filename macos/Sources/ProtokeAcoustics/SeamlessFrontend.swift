#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import ProtokeNumerics

/// Native port of the SeamlessM4T (w2v-BERT 2.0) feature extractor used by the music-lyrics model:
/// Kaldi-style 80-bin log-mel filterbank (25 ms Povey window, 10 ms hop, pre-emphasis 0.97, DC removal,
/// 16-bit scaling), per-window mean/variance normalisation (ddof 1), stride-2 stacking to 160 features.
/// Checked against the model publisher's `frontend-golden.json` by `protokealign frontend-check`.
public struct SeamlessFrontend: Sendable {
    public static let sampleRate = 16_000
    static let frameLength = 400, hop = 160, fftLength = 512, bins = 257, mels = 80
    let window: [Double]
    let filters: [Double]  // mels × bins, row-major

    public init() {
        window = (0..<Self.frameLength).map { n in
            pow(0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(Self.frameLength - 1)), 0.85)
        }
        func mel(_ f: Double) -> Double { 1127 * log(1 + f / 700) }
        let low = mel(20), high = mel(Double(Self.sampleRate / 2))
        let centres = (0..<(Self.mels + 2)).map { low + (high - low) * Double($0) / Double(Self.mels + 1) }
        let binWidth = Double(Self.sampleRate) / Double(Self.fftLength)
        var filters = [Double](repeating: 0, count: Self.mels * Self.bins)
        for k in 0..<Self.bins {
            let f = mel(binWidth * Double(k))
            for m in 0..<Self.mels {
                let down = (f - centres[m]) / (centres[m + 1] - centres[m])
                let up = (centres[m + 2] - f) / (centres[m + 2] - centres[m + 1])
                filters[m * Self.bins + k] = max(0, min(down, up))
            }
        }
        self.filters = filters
    }

    /// Returns `(features [frames × 160], mask [frames])`; empty when the audio is shorter than one frame.
    public func features(_ samples: ArraySlice<Float>) -> (features: [Float], mask: [Int64], frames: Int) {
        let n = samples.count
        guard n >= Self.frameLength else { return ([], [], 0) }
        let count = 1 + (n - Self.frameLength) / Self.hop
        #if canImport(Accelerate)
        guard let setup = vDSP_DFT_zrop_CreateSetupD(nil, vDSP_Length(Self.fftLength), .FORWARD) else { return ([], [], 0) }
        defer { vDSP_DFT_DestroySetupD(setup) }
        var even = [Double](repeating: 0, count: Self.fftLength / 2), odd = even
        var real = even, imaginary = even
        #else
        let transform = RealTransform(size: Self.fftLength)
        #endif
        var logMel = [Double](repeating: 0, count: count * Self.mels)
        var buffer = [Double](repeating: 0, count: Self.fftLength)
        var power = [Double](repeating: 0, count: Self.bins)
        let base = samples.startIndex
        for frame in 0..<count {
            let offset = base + frame * Self.hop
            var mean = 0.0
            for i in 0..<Self.frameLength {
                buffer[i] = Double(samples[offset + i]) * 32768
                mean += buffer[i]
            }
            mean /= Double(Self.frameLength)
            for i in 0..<Self.frameLength { buffer[i] -= mean }
            for i in stride(from: Self.frameLength - 1, through: 1, by: -1) { buffer[i] -= 0.97 * buffer[i - 1] }
            buffer[0] *= 1 - 0.97
            for i in 0..<Self.frameLength { buffer[i] *= window[i] }
            for i in Self.frameLength..<Self.fftLength { buffer[i] = 0 }
            #if canImport(Accelerate)
            for i in 0..<(Self.fftLength / 2) {
                even[i] = buffer[2 * i]
                odd[i] = buffer[2 * i + 1]
            }
            vDSP_DFT_ExecuteD(setup, even, odd, &real, &imaginary)
            // vDSP's real forward transform is twice the mathematical DFT; DC and Nyquist are packed.
            power[0] = pow(real[0] / 2, 2)
            power[Self.bins - 1] = pow(imaginary[0] / 2, 2)
            for k in 1..<(Self.bins - 1) { power[k] = (real[k] * real[k] + imaginary[k] * imaginary[k]) / 4 }
            #else
            power = transform.power(buffer)
            #endif
            for m in 0..<Self.mels {
                var energy = 0.0
                let row = m * Self.bins
                for k in 0..<Self.bins where filters[row + k] != 0 { energy += filters[row + k] * power[k] }
                logMel[frame * Self.mels + m] = log(max(1.192092955078125e-07, energy))
            }
        }
        // per-mel-bin normalisation over this window, ddof = 1
        for m in 0..<Self.mels {
            var mean = 0.0
            for t in 0..<count { mean += logMel[t * Self.mels + m] }
            mean /= Double(count)
            var variance = 0.0
            for t in 0..<count { variance += pow(logMel[t * Self.mels + m] - mean, 2) }
            variance /= Double(max(1, count - 1))
            let scale = 1 / sqrt(variance + 1e-7)
            for t in 0..<count { logMel[t * Self.mels + m] = (logMel[t * Self.mels + m] - mean) * scale }
        }
        let padded = count + count % 2
        let stacked = padded / 2
        var out = [Float](repeating: 1, count: stacked * 2 * Self.mels)
        for t in 0..<count {
            for m in 0..<Self.mels { out[t * Self.mels + m] = Float(logMel[t * Self.mels + m]) }
        }
        var mask = [Int64](repeating: 1, count: stacked)
        if count % 2 == 1 { mask[stacked - 1] = 0 }
        return (out, mask, stacked)
    }
}
