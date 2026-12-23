#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import ProtokeNumerics
import ProtokePerformance

/// Deterministic acoustic channels on a 10 ms hop for one vocal source (and the master's level):
/// level, 80–1000 Hz and 4–12 kHz band levels, spectral flatness, positive log-spectral flux and
/// centroid from a 25 ms Hann window at 32 kHz; YIN F0 and voicing at 16 kHz (64 ms frame).
/// No model and no lyrics: changing either never invalidates these channels.
public enum ChannelAnalyser {
    public static let rate = 32_000
    static let hop = 320, windowLength = 800, fftLength = 1024

    public static func sourceSampleRate(_ url: URL) throws -> Int {
        try AnalysisAudio.sampleRate(url)
    }

    public static func decode(_ url: URL, rate: Int) throws -> [Float] {
        try AnalysisAudio.decode(url, rate: rate)
    }

    public static func spectral(_ x: [Float], frames: Int) -> (level: [Float], low: [Float], high: [Float], flatness: [Float], flux: [Float], centroid: [Float]) {
        let half = fftLength / 2
        let window = (0..<windowLength).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(windowLength))) }
        let binWidth = Float(rate) / Float(fftLength)
        let lowBins = Int((80 / binWidth).rounded(.up))...Int(1000 / binWidth)
        let highBins = Int((4000 / binWidth).rounded(.up))...Int(12000 / binWidth)
        var level = [Float](repeating: -120, count: frames), low = level, high = level
        var flatness = [Float](repeating: 0, count: frames), flux = flatness, centroid = flatness
        #if canImport(Accelerate)
        guard let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(fftLength), .FORWARD) else {
            return (level, low, high, flatness, flux, centroid)
        }
        defer { vDSP_DFT_DestroySetup(setup) }
        var even = [Float](repeating: 0, count: half), odd = even, real = even, imaginary = even
        #else
        let transform = RealTransform(size: fftLength)
        #endif
        var buffer = [Float](repeating: 0, count: fftLength)
        var power = [Float](repeating: 0, count: half + 1)
        var previous = [Float](repeating: 0, count: half + 1)
        for f in 0..<frames {
            let centre = f * hop
            for i in 0..<fftLength { buffer[i] = 0 }
            for i in 0..<windowLength {
                let j = centre - windowLength / 2 + i
                if j >= 0, j < x.count { buffer[i] = x[j] * window[i] }
            }
            #if canImport(Accelerate)
            for i in 0..<half {
                even[i] = buffer[2 * i]
                odd[i] = buffer[2 * i + 1]
            }
            vDSP_DFT_Execute(setup, even, odd, &real, &imaginary)
            power[0] = real[0] * real[0] / 4 + 1e-12
            power[half] = imaginary[0] * imaginary[0] / 4 + 1e-12
            for k in 1..<half { power[k] = (real[k] * real[k] + imaginary[k] * imaginary[k]) / 4 + 1e-12 }
            #else
            for (k, value) in transform.power(buffer.map(Double.init)).enumerated() { power[k] = Float(value) + 1e-12 }
            #endif
            var total: Float = 0, lowSum: Float = 0, highSum: Float = 0, logSum: Float = 0, weighted: Float = 0, rise: Float = 0
            for k in 0...half {
                let p = power[k]
                total += p
                weighted += p * Float(k) * binWidth
                if lowBins.contains(k) { lowSum += p }
                if highBins.contains(k) { highSum += p }
                let l = log(p)
                logSum += l
                if f > 0 { rise += max(0, l - previous[k]) }
                previous[k] = l
            }
            let n = Float(half + 1)
            level[f] = 10 * log10(total)
            low[f] = 10 * log10(lowSum + 1e-12)
            high[f] = 10 * log10(highSum + 1e-12)
            flatness[f] = 10 * log10(exp(logSum / n) / (total / n))
            flux[f] = f > 0 ? rise / n : 0
            centroid[f] = weighted / total
        }
        return (level, low, high, flatness, flux, centroid)
    }

    /// YIN (de Cheveigné & Kawahara 2002) at 16 kHz: 10 ms hop, 768-sample integration, 70–1100 Hz.
    /// Voicing is 1 − the minimum cumulative-mean-normalised difference, clamped to [0, 1].
    public static func pitch(_ x16: [Float], frames: Int) -> (f0: [Float], voicing: [Float]) {
        let hop = 160, integration = 768
        let minLag = Int(16_000 / 1100.0), maxLag = Int((16_000 / 70.0).rounded(.up))
        var f0 = [Float](repeating: 0, count: frames), voicing = f0
        var d = [Float](repeating: 0, count: maxLag + 2)
        var cmnd = d
        for f in 0..<frames {
            let start = f * hop - (integration + maxLag) / 2
            guard start >= 0, start + integration + maxLag + 1 < x16.count else { continue }
            x16.withUnsafeBufferPointer { p in
                let base = p.baseAddress! + start
                for tau in 1...(maxLag + 1) {
                    var value: Float = 0
                    #if canImport(Accelerate)
                    vDSP_distancesq(base, 1, base + tau, 1, &value, vDSP_Length(integration))
                    #else
                    var lanes = SIMD8<Float>.zero
                    for i in Swift.stride(from: 0, to: integration, by: 8) {
                        let pair = UnsafeRawPointer(base + i).loadUnaligned(as: SIMD8<Float>.self) - UnsafeRawPointer(base + tau + i).loadUnaligned(as: SIMD8<Float>.self)
                        lanes += pair * pair
                    }
                    value = lanes.sum()
                    #endif
                    d[tau] = value
                }
            }
            var running: Float = 0
            cmnd[0] = 1
            for tau in 1...(maxLag + 1) {
                running += d[tau]
                cmnd[tau] = running > 0 ? d[tau] * Float(tau) / running : 1
            }
            var best = minLag, bestValue = Float.infinity
            var chosen: Int?
            for tau in minLag...maxLag {
                if cmnd[tau] < bestValue { bestValue = cmnd[tau]; best = tau }
                if chosen == nil, cmnd[tau] < 0.2 {
                    var t = tau
                    while t + 1 <= maxLag, cmnd[t + 1] < cmnd[t] { t += 1 }
                    chosen = t
                }
            }
            let tau = chosen ?? best
            voicing[f] = max(0, min(1, 1 - cmnd[tau]))
            if cmnd[tau] < 0.35, tau > minLag, tau < maxLag {
                let a = cmnd[tau - 1], b = cmnd[tau], c = cmnd[tau + 1]
                let denominator = a - 2 * b + c
                let shift = denominator != 0 ? 0.5 * (a - c) / denominator : 0
                f0[f] = 16_000 / (Float(tau) + max(-0.5, min(0.5, shift)))
            }
        }
        return (f0, voicing)
    }

    /// Channels for `vocal` (or the master when no vocal source exists) on the master clock.
    public static func analyse(master: URL, vocal: URL?) throws -> (PerformanceChannels, master16: [Float]) {
        let master32 = try decode(master, rate: rate)
        let voice32 = try vocal.map { try decode($0, rate: rate) } ?? master32
        let frames = master32.count / hop
        let s = spectral(voice32, frames: frames)
        let m: [Float]? = vocal == nil ? nil : spectral(master32, frames: frames).level
        let master16 = try decode(master, rate: 16_000)
        let voice16 = try vocal.map { try decode($0, rate: 16_000) } ?? master16
        let p = pitch(voice16, frames: frames)
        return (PerformanceChannels(origin: 0, hop: Double(hop) / Double(rate), level: s.level, low: s.low, high: s.high,
                                    flatness: s.flatness, flux: s.flux, centroid: s.centroid, f0: p.f0, voicing: p.voicing,
                                    masterLevel: m), master16)
    }
}
