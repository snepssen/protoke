#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import ProtokeNumerics
import ProtokePhonetics

public struct Spectrogram: Codable, Sendable {
    public struct Frame: Codable, Sendable {
        public let centreSample: Int64
        public let rms: Float
        public let spectralFlux: Float
        public let centroidHz: Float
        public let highFrequencyRatio: Float
        public let logMagnitudeDB: [Float]
        public let periodicity: Float?
        public let pitchHz: Float?
        public let bandEnvelope: [Float]?
    }

    public let sampleRate: Int
    public let fftSize: Int
    public let hop: Int
    public let frames: [Frame]

    public static func analyse(_ input: AcousticInput, start: Double = 0, duration: Double = 5,
                               sampleRate: Int = 16_000, fftSize: Int = 512, hop: Int = 80) throws -> Self {
        guard start.isFinite, (0...1800).contains(start), duration.isFinite, (0...30).contains(duration),
              duration > 0, (8000...48000).contains(sampleRate),
              [128, 256, 512, 1024, 2048].contains(fftSize), (1...fftSize).contains(hop),
              Int(duration * Double(sampleRate)) / hop * fftSize < 16_000_000 else {
            throw PhoneticError.invalid("Use an excerpt of up to 30 seconds with a supported FFT and hop.")
        }
        let audio = try AnalysisAudio.prepare(input, rate: sampleRate)
        let first = Int64((start * Double(sampleRate)).rounded())
        let last = min(audio.sampleCount, first + Int64((duration * Double(sampleRate)).rounded()))
        guard last > first else {
            throw PhoneticError.invalid("The spectrogram range is outside the song.")
        }
        var frames = [Frame]()
        try visit(audio, range: first..<last, rate: sampleRate, size: fftSize, hop: hop, keepSpectrum: true) {
            frames.append($0)
        }
        return Self(sampleRate: sampleRate, fftSize: fftSize, hop: hop, frames: frames)
    }

    public static func refine(_ report: PhoneticAlignment, with input: AcousticInput,
                              radiusMilliseconds: Int = 150, policy: BoundaryRefiner.Policy = .legacy) throws -> PhoneticAlignment {
        let rate = report.sampleRate
        guard (8000...48000).contains(rate) else {
            throw PhoneticError.invalid("Spectral refinement requires an 8–48 kHz report.")
        }
        let hop = rate / 200
        let audio = try AnalysisAudio.prepare(input, rate: rate)
        guard report.sampleCount > 0, abs(audio.sampleCount - report.sampleCount) <= Int64(hop) else {
            throw PhoneticError.invalid("Use the same audio and timeline as the coarse alignment.")
        }
        var features = [SpectralFeatures]()
        try visit(audio, range: 0..<report.sampleCount, rate: rate, size: rate > 24_000 ? 1024 : 512,
                  hop: hop, keepSpectrum: false, measureArticulation: policy == .articulation) { frame in
            let articulation = frame.periodicity.flatMap { value in
                frame.bandEnvelope.map { ArticulationFeatures(periodicity: value, pitchHz: frame.pitchHz, envelope: $0) }
            }
            features.append(SpectralFeatures(rms: frame.rms, flux: frame.spectralFlux,
                                             highFrequencyRatio: frame.highFrequencyRatio, centroidHz: frame.centroidHz,
                                             articulation: articulation))
        }
        return try BoundaryRefiner().refine(report, features: features, hop: hop, radiusMilliseconds: radiusMilliseconds,
                                            policy: policy)
    }

    private static func visit(_ audio: AnalysisAudio, range: Range<Int64>, rate: Int, size fftSize: Int, hop: Int,
                              keepSpectrum: Bool, measureArticulation: Bool = false, consume: (Frame) -> Void) throws {
        #if canImport(Accelerate)
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD) else {
            throw PhoneticError.invalid("Could not initialise the spectral analyser.")
        }
        defer { vDSP_DFT_DestroySetup(setup) }
        #else
        let transform = RealTransform(size: fftSize)
        #endif

        let bins = fftSize / 2 + 1
        let frequencyStep = Float(rate) / Float(fftSize)
        #if canImport(Accelerate)
        let zeros = [Float](repeating: 0, count: fftSize)
        var real = zeros
        var imaginary = zeros
        var window = zeros
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        #else
        let window = (0..<fftSize).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(fftSize))) }
        #endif
        var previous: [Float]?
        for (index, centre) in stride(from: range.lowerBound, to: range.upperBound, by: hop).enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let samples = audio.window(start: centre - Int64(fftSize / 2), count: fftSize, normalize: false)
            let rms = sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(fftSize))
            let tapered = zip(samples, window).map(*)
            #if canImport(Accelerate)
            vDSP_DFT_Execute(setup, tapered, zeros, &real, &imaginary)
            let power = (0..<bins).map { (real[$0] * real[$0] + imaginary[$0] * imaginary[$0]) }
            #else
            let power = transform.power(tapered.map(Double.init)).map { Float($0) }
            #endif
            let total = power.reduce(0, +)
            let distribution = power.map { total > 0 ? $0 / total : 0 }
            let centroid = distribution.enumerated().reduce(Float(0)) { $0 + Float($1.offset) * frequencyStep * $1.element }
            let highStart = Int(ceil(3000 / frequencyStep))
            let highRatio = distribution.dropFirst(highStart).reduce(0, +)
            let flux = previous.map { zip(distribution, $0).reduce(Float(0)) { $0 + max(0, $1.0 - $1.1) } } ?? 0
            let magnitudeScale = Float(fftSize) * Float(fftSize) / 16
            let logMagnitude = keepSpectrum ? power.map { 10 * log10(max(1e-12, $0 / magnitudeScale)) } : []
            let voiced = measureArticulation && rms >= 0.0015 ? periodicity(samples, rate: rate) : nil
            let envelope: [Float]?
            if measureArticulation {
                let edges = [0, 400, 900, 1700, 3000].map { min(bins, Int(Float($0) / frequencyStep)) } + [bins]
                envelope = zip(edges, edges.dropFirst()).map { distribution[$0..<$1].reduce(0, +) }
            } else { envelope = nil }
            consume(Frame(centreSample: centre, rms: rms, spectralFlux: flux, centroidHz: centroid,
                          highFrequencyRatio: highRatio, logMagnitudeDB: logMagnitude,
                          periodicity: measureArticulation ? voiced?.strength ?? 0 : nil,
                          pitchHz: voiced?.pitch, bandEnvelope: envelope))
            previous = distribution
        }
    }

    private static func periodicity(_ signal: [Float], rate: Int) -> (strength: Float, pitch: Float)? {
        let decimation = max(1, rate / 4000)
        let effective = Float(rate) / Float(decimation)
        let mono = stride(from: 0, to: signal.count, by: decimation).map { signal[$0] }
        let low = max(2, Int(effective / 520)), high = min(mono.count / 2, Int(effective / 70))
        guard low + 2 < high else { return nil }
        var correlations = [Float](repeating: 0, count: high + 1)
        for lag in low...high {
            var dot: Float = 0, a: Float = 0, b: Float = 0
            for i in 0..<(mono.count - lag) {
                let x = mono[i], y = mono[i + lag]
                a += x * x
                b += y * y
                dot += x * y
            }
            if a > 0 && b > 0 { correlations[lag] = dot / sqrt(a * b) }
        }
        let maxCorrelation = correlations.max() ?? 0
        guard maxCorrelation >= 0.40,
              let lag = (low + 1..<high).first(where: { correlations[$0] >= maxCorrelation * 0.90
                  && correlations[$0] >= correlations[$0 - 1] && correlations[$0] >= correlations[$0 + 1] }) else { return nil }
        return (correlations[lag], effective / Float(lag))
    }
}
