import Foundation
import ProtokeNumerics

/// `face_audio.VocalTrack`, or with `evidence` `performance_evidence.Evidence`.
struct Vocals: Decodable {
    struct Evidence: Decodable {
        let rate, duration: Double
        let includeGaps: Bool
        let times, f0, voicing, centroid, continuity, attack, release, light: Packed
        /// One tag per frame, as an index into `tags`.
        let classes: Packed, tags: [String]
        let groove: Groove?
    }
    struct Groove: Decodable { let grid: Double, phases, gains: Packed }
    private enum CodingKeys: String, CodingKey { case levels, strengths, frameRate, threshold, evidence }

    let levels, strengths: [Double]
    let frameRate, threshold: Double
    let evidence: Evidence?

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        levels = try c.decode(Packed.self, forKey: .levels).values
        strengths = try c.decode(Packed.self, forKey: .strengths).values
        frameRate = try c.decode(Double.self, forKey: .frameRate)
        threshold = try c.decode(Double.self, forKey: .threshold)
        evidence = try c.decodeIfPresent(Evidence.self, forKey: .evidence)
        if let e = evidence {
            let n = e.times.values.count
            guard n > 0, [levels, strengths, e.f0.values, e.voicing.values, e.centroid.values, e.continuity.values, e.attack.values,
                          e.release.values, e.light.values, e.classes.values].allSatisfy({ $0.count == n }),
                  e.classes.values.allSatisfy({ $0 >= 0 && Int($0) < e.tags.count }) else { throw CharacterError("The evidence channels disagree.") }
        }
    }

    func index(_ time: Double) -> Int {
        if let e = evidence { return bisectRight(e.times.values, even(time * e.rate)) - 1 }
        return Int(time * frameRate)
    }

    func level(_ time: Double) -> Double {
        let i = index(time)
        return levels.indices.contains(i) ? levels[i] : 0
    }

    func singing(_ time: Double) -> Bool {
        let i = index(time)
        return (strengths.indices.contains(i) ? strengths[i] : 0) >= threshold
    }

    func segments(_ start: Double, _ end: Double, minimum: Double) -> [(Double, Double)] {
        if let e = evidence { return segments(e, start, end, minimum: minimum) }
        var found: [(Double, Double)] = [], run: Int?
        let last = min(index(end), strengths.count), first = max(0, index(start))
        if first < last {
            for i in first..<last {
                if strengths[i] >= threshold { if run == nil { run = i } }
                else if let from = run { found.append((Double(from) / frameRate, Double(i) / frameRate)); run = nil }
            }
        }
        if let from = run { found.append((Double(from) / frameRate, Double(last) / frameRate)) }
        var merged: [(Double, Double)] = []
        for segment in found {
            if let previous = merged.last, segment.0 - previous.1 <= 0.25 { merged[merged.count - 1].1 = segment.1 }
            else { merged.append(segment) }
        }
        return merged.filter { $0.1 - $0.0 >= minimum }
    }

    private func segments(_ e: Evidence, _ start: Double, _ end: Double, minimum: Double) -> [(Double, Double)] {
        guard e.includeGaps else { return [] }
        let times = e.times.values
        let low = bisectLeft(times, even(start * e.rate)), high = bisectLeft(times, even(end * e.rate))
        guard low <= high else { return [] }
        var spans: [(Double, Double)] = [], run: Double?
        for i in low...high {
            if i < high && strengths[i] >= threshold {
                if run == nil { run = times[i] / e.rate }
            } else if let from = run {
                let stop = i < times.count ? times[i] / e.rate : e.duration
                if let previous = spans.last, from - previous.1 < 0.14 { spans[spans.count - 1].1 = stop }
                else { spans.append((pyMax(start, from), pyMin(stop, end))) }
                run = nil
            }
        }
        return spans.filter { $0.1 - $0.0 >= pyMin(0.12, minimum) }
    }

    func tag(_ i: Int, _ e: Evidence) -> String { e.tags[Int(e.classes.values[i])] }

    func inflect(_ time: Double, _ base: Mouth, _ e: Evidence) -> Mouth {
        let i = index(time)
        guard i >= 0, i < levels.count, tag(i, e) == "voiced" else { return base }
        let j = max(0, i - Int(even(0.08 * frameRate)))
        let a = e.f0.values[j], b = e.f0.values[i]
        if a <= 0 || e.voicing.values[j] < 0.55 { return base }
        let bend = pyMax(-0.05, pyMin(0.05, log2(b / a) * 0.1))
        let resonance = pyMax(-0.035, pyMin(0.035, (e.centroid.values[i] - e.centroid.values[j]) / 25000))
        var mouth = base
        mouth.aperture = pyMin(1, pyMax(0, base.aperture + bend))
        mouth.curve = base.curve + resonance
        return mouth
    }

    func mouth(_ time: Double, _ e: Evidence) -> Mouth {
        let i = max(0, min(index(time), levels.count - 1))
        switch tag(i, e) {
        case "frication": return Visemes.shapes["ff"]!
        case "narrow tone": return Mouth(0.33, 0.41, 0.13)
        case "low resonance": return Mouth(0.76, 0.06, 0.36)
        case "voiced":
            let previous = e.f0.values[max(0, i - 5)]
            let delta = previous != 0 ? pyMax(-0.05, pyMin(0.05, (e.f0.values[i] - previous) / 4000)) : 0
            return Mouth(0.78, 0.48, 0.29 + delta)
        default: return Mouth(0.77, 0.21, 0.3)
        }
    }

    /// The head's clock and gain on the measured beat grid.
    func motion(_ time: Double, tempo: Double, phase: Double, manual: Bool) -> (Double, Double) {
        guard let groove = evidence?.groove, !groove.gains.values.isEmpty else { return (time, 1) }
        let phases = groove.phases.values, gains = groove.gains.values
        let pos = pyMax(0, pyMin(Double(gains.count - 1), time / groove.grid)), j = Int(pos), k = min(j + 1, gains.count - 1)
        func mix(_ v: [Double]) -> Double { v[j] + (v[k] - v[j]) * (pos - Double(j)) }
        return (manual ? time : phase + mix(phases) * 60 / tempo, mix(gains))
    }
}
