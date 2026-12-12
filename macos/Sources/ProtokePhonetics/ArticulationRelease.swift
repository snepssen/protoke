import Foundation

/// Local signal properties measured independently of the phoneme recogniser.
public struct ArticulationFeatures: Equatable, Sendable {
    public let periodicity: Float
    public let pitchHz: Float?
    public let envelope: [Float]

    public init(periodicity: Float, pitchHz: Float?, envelope: [Float]) {
        self.periodicity = periodicity
        self.pitchHz = pitchHz
        self.envelope = envelope
    }
}

public struct ArticulationRelease: Codable, Equatable, Sendable {
    public enum Sound: String, Codable, Sendable { case vowel, nasal, fricative }

    public let end: Int64
    public let sound: Sound
    public let consistency: Float
    public let stoppedAtNextPhone: Bool

    static func locate(symbol: Character, range: SampleSpan, nextOnset: Int64, sampleRate: Int,
                       hop: Int, features: [SpectralFeatures]) -> Self? {
        let sound: Sound, maxMilliseconds: Int
        if "aeiouyɑɐɒæɛəɚɝɜɞɘɤɨɪɵɶɔœøɯʊʌɷʉʏ".contains(symbol) { sound = .vowel; maxMilliseconds = 1300 }
        else if "mnŋɲɳ".contains(symbol) { sound = .nasal; maxMilliseconds = 470 }
        else if "fsʃʒzθðçxɣɸβv".contains(symbol) { sound = .fricative; maxMilliseconds = 570 }
        else { return nil }
        let step = Int64(hop)
        let start = Int((range.end + step - 1) / step)
        let limit = min(features.count, Int(nextOnset / step), start + sampleRate * maxMilliseconds / (hop * 1000))
        let minimum = max(4, sampleRate / (18 * hop))
        let silenceFrames = max(3, sampleRate / (35 * hop))
        guard start >= 2, limit - start >= minimum else { return nil }
        let seedStart = max(Int(range.start / step), start - max(4, sampleRate / (28 * hop)))
        guard seedStart < start,
              let seed = features[seedStart..<start].filter({ f in
                  guard let a = f.articulation, f.rms > 0.0015 else { return false }
                  return sound == .fricative ? f.highFrequencyRatio >= 0.18 : a.periodicity >= 0.66
              }).max(by: { $0.rms < $1.rms }), let source = seed.articulation else { return nil }
        var good = 0, last = start, misses = 0
        var pitch = source.pitchHz
        for i in start..<limit {
            let frame = features[i]
            guard let detail = frame.articulation, detail.envelope.count == source.envelope.count else { break }
            let distance = zip(detail.envelope, source.envelope).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / 2
            let energetic = frame.rms > max(0.0015, seed.rms * 0.22)
            let coherent: Bool
            if sound == .fricative {
                coherent = frame.highFrequencyRatio >= 0.17 && distance < 0.32
            } else {
                let pitchRatio = pitch.flatMap { f in detail.pitchHz.map { $0 / f } }
                let nearPitch = pitchRatio.map { (0.76...1.31).contains($0) || (0.46...0.54).contains($0) || (1.85...2.15).contains($0) } ?? false
                coherent = nearPitch && detail.periodicity >= 0.64 && distance < (sound == .nasal ? 0.25 : 0.36)
                if coherent, let next = detail.pitchHz, let change = pitchRatio, (0.76...1.31).contains(change) { pitch = next }
            }
            if energetic && coherent {
                good += 1
                last = i + 1
                misses = 0
            } else {
                misses += 1
                if misses >= silenceFrames { break }
            }
        }
        let consistency = Float(good) / Float(max(1, last - start))
        guard good >= minimum, consistency >= 0.73 else { return nil }
        // Extending all the way through an open search budget lacks a release.
        let atNeighbour = last == limit && Int(nextOnset / step) == limit
        guard last < limit || atNeighbour else { return nil }
        return Self(end: min(nextOnset, Int64(last) * step), sound: sound, consistency: consistency, stoppedAtNextPhone: atNeighbour)
    }
}
