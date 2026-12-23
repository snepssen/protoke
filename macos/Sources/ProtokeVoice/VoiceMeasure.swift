import Foundation
import ProtokeAudio
import ProtokeNumerics

/// `face_audio.VocalTrack.measure`: how loud the voice is and how surely it is
/// singing, 50 times a second. No lyric is involved, so a yodel or a held
/// "ahh" counts like any word.
public struct VoiceMeasure: Sendable {
    public static let frameRate = 50.0
    static let sampleRate = 4000
    /// Syllables per second: the range that separates voice from accompaniment.
    static let slowest = 2.0, fastest = 10.0
    /// The least fluctuation that can count as a voice, so a steady pad is not one.
    static let modulationFloor = 0.01

    public let levels, strengths: [Double]

    /// `isolated` for a separated vocal, where being loud is being sung. In a
    /// full mix the level also has to fluctuate like syllables.
    public init(_ audio: URL, isolated: Bool) throws {
        self.init(samples: try AudioDecoder.voiceBand(audio, rate: Self.sampleRate), isolated: isolated)
    }

    init(samples: [Float], isolated: Bool) {
        levels = Self.envelope(samples)
        strengths = isolated ? Self.movingAverage(levels, max(1, Int(Self.frameRate * 0.12))) : Self.voiced(levels)
    }

    static func envelope(_ samples: [Float]) -> [Double] {
        let window = max(1, Int(Double(sampleRate) / frameRate))
        let raw = (0..<samples.count / window).map { frame -> Double in
            var total = 0.0
            for i in frame * window..<(frame + 1) * window { total += Double(samples[i]) * Double(samples[i]) }
            return (total / Double(window)).squareRoot()
        }
        guard let loudest = raw.max() else { return [] }
        let typical = raw.sorted()[Int(Double(raw.count) * 0.92)]
        let reference = typical != 0 ? typical : loudest != 0 ? loudest : 1
        return raw.map { pyMin(1, $0 / reference) }
    }

    static func movingAverage(_ values: [Double], _ window: Int) -> [Double] {
        if window <= 1 { return values }
        let half = window / 2
        return values.indices.map { i in
            let slice = values[max(0, i - half)..<min(values.count, i + half + 1)]
            return pySum(slice) / Double(slice.count)
        }
    }

    static func voiced(_ levels: [Double]) -> [Double] {
        if levels.isEmpty { return [] }
        let slow = movingAverage(levels, Int(frameRate / slowest) | 1)
        let modulation = movingAverage(zip(levels, slow).map { abs($0 - $1) }, max(1, Int(frameRate / fastest) * 3))
        let high = modulation.sorted()[min(modulation.count - 1, Int(Double(modulation.count) * 0.95))]
        let peak = pyMax(modulationFloor, high != 0 ? high : modulation.max()!)
        return zip(modulation, levels).map { pyMin(1, $0 / peak) * pyMin(1, $1 / 0.35) }
    }
}

/// `video_effects.estimate_tempo`: the beat, where it falls, and how far it
/// stands above every other candidate.
public struct Tempo: Sendable, Equatable {
    public let bpm: Double?
    public let phase, confidence: Double
    static let none = Tempo(bpm: nil, phase: 0, confidence: 0)

    public static func estimate(_ audio: URL, seconds: Double = 90) throws -> Tempo {
        estimate(samples: try AudioDecoder.floats(audio, rate: 400, seconds: seconds), rate: 400)
    }

    static func estimate(samples: [Float], rate: Double) -> Tempo {
        let hop = max(1, Int(even(rate / 40))), frameRate = rate / Double(hop)
        let envelope = (0..<samples.count / hop).map { frame in
            (pySum(samples[frame * hop..<(frame + 1) * hop].lazy.map { Double($0) * Double($0) }) / Double(hop)).squareRoot()
        }
        guard envelope.count >= 80 else { return .none }
        let novelty = onsets(envelope, frameRate)
        return novelty.isEmpty ? .none : beat(novelty, frameRate, 60, 180)
    }

    package static func onsets(_ envelope: [Double], _ frameRate: Double) -> [Double] {
        let span = max(1, Int(even(frameRate * 0.2)))
        let novelty = envelope.indices.map { i -> Double in
            let history = envelope[max(0, i - span)..<i]
            return pyMax(0, envelope[i] - (history.isEmpty ? envelope[i] : pySum(history) / Double(history.count)))
        }
        let peak = novelty.max() ?? 0
        return peak <= 1e-8 ? [] : novelty.map { $0 / peak }
    }

    package static func beat(_ novelty: [Double], _ frameRate: Double, _ minimum: Int, _ maximum: Int) -> Tempo {
        var candidates: [(score: Double, lag: Int)] = [], seen: Set<Int> = []
        for bpm in minimum...maximum {
            let lag = max(1, Int(even(frameRate * 60 / Double(bpm))))
            guard seen.insert(lag).inserted else { continue }
            let score = lag < novelty.count ? pySum((lag..<novelty.count).lazy.map { novelty[$0] * novelty[$0 - lag] }) : 0
            candidates.append((score / Double(max(1, novelty.count - lag)), lag))
        }
        guard let (score, lag) = candidates.max(by: { ($0.score, $0.lag) < ($1.score, $1.lag) }), score > 1e-5 else { return .none }
        let average = pySum(candidates.map(\.score)) / Double(candidates.count)
        var best = (offset: 0, energy: -1.0)
        for offset in 0..<lag {
            let energy = pySum(stride(from: offset, to: novelty.count, by: lag).lazy.map { novelty[$0] })
            if energy > best.energy { best = (offset, energy) }
        }
        return Tempo(bpm: pyRound(frameRate * 60 / Double(lag), 1), phase: Double(best.offset) / frameRate,
                     confidence: pyMax(0, average > 0 ? score / average - 1 : 0))
    }
}
