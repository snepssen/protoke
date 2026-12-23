import Foundation
import ProtokeNumerics

public struct EvidenceError: LocalizedError, Sendable {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// What the character and Auto Director follow in a song's acoustic timeline
/// (`protoke.acoustic-performance/2`): `performance_evidence.Evidence`.
///
/// Every channel has one value per timeline frame. An event nobody transcribed
/// counts like a word; `tags` describe the sound, never what was sung.
public struct AcousticEvidence: Sendable {
    public struct Timeline: Decodable, Sendable {
        struct Region: Decodable { let start, end: Double }
        struct Event: Decodable {
            let start, end, detectionConfidence: Double
            let articulationOnsets: [Double], unvoiced: [Region]
            let linkedWords: Links?
        }
        /// Only whether an event has words matters here.
        struct Links: Decodable {
            let isEmpty: Bool
            init(from decoder: any Decoder) throws { isEmpty = try decoder.unkeyedContainer().isAtEnd }
        }
        struct Channels: Decodable { let origin, hop: Double, level, f0, voicing, high, low, flatness, centroid: [Double] }
        let schema: String, sampleRate: Double
        let channels: Channels, events: [Event]
    }

    /// The parts of a musical structure that move the head.
    public struct Structure: Decodable, Sendable {
        struct Event: Decodable { let kind: String, time: Double? }
        struct Tempo: Decodable {
            struct Local: Decodable { let time, confidence: Double }
            let local: [Local]
        }
        struct Section: Decodable { let start: Double, tags: [String: Double] }
        struct Channels: Decodable { let energy, bass, drums: [Double] }
        let grid: Double, events: [Event], tempo: Tempo, sections: [Section], channels: Channels
    }

    public struct Groove: Sendable { public let grid: Double, phases, gains: [Double] }

    public static let schema = "protoke.acoustic-performance/2"
    public static let tags = ["frication", "low resonance", "narrow tone", "unknown", "unvoiced", "voiced"]
    public static let threshold = 0.36

    /// Frame positions in samples of the master clock.
    public let times: [Double]
    public private(set) var levels, activity, attack, release, continuity, light: [Double]
    public private(set) var noise: [Bool]
    /// Indexes into `tags`.
    public private(set) var classes: [Int]
    public let frameRate: Double
    public let groove: Groove?

    /// `mixed` when no source is the voice alone: quiet events without words
    /// are then as likely to be an instrument.
    public init(_ timeline: Timeline, mixed: Bool, structure: Structure? = nil) throws {
        let c = timeline.channels, n = c.level.count, hop = c.hop, rate = timeline.sampleRate
        guard timeline.schema == Self.schema, n > 0, rate > 0, hop > 0,
              [c.f0, c.voicing, c.high, c.low, c.flatness, c.centroid].allSatisfy({ $0.count == n }) else {
            throw EvidenceError("The acoustic timeline is incomplete.")
        }
        // Python cannot round infinity either, and refuses the timeline.
        func sample(_ time: Double) throws -> Double {
            guard (time * rate).isFinite else { throw EvidenceError("The acoustic timeline has an impossible time.") }
            return even(time * rate)
        }
        guard (0.04 / hop).isFinite else { throw EvidenceError("The acoustic timeline has an impossible step.") }
        // Adding zero turns -0 into 0: the clock is whole samples.
        let times = try (0..<n).map { try sample(c.origin + Double($0) * hop) + 0 }
        func index(_ time: Double) throws -> Int { bisectRight(times, try sample(time)) - 1 }
        func indices(_ a: Double, _ b: Double) throws -> (Int, Int) { (bisectLeft(times, try sample(a)), bisectLeft(times, try sample(b))) }

        var activity = [Double](repeating: 0, count: n), attack = activity, release = activity
        var noise = [Bool](repeating: false, count: n)
        for event in timeline.events {
            let (low, high) = try indices(event.start, event.end), confidence = clamp(event.detectionConfidence)
            if mixed && event.linkedWords?.isEmpty ?? true && confidence < 0.8 { continue }
            if low < high { for i in low..<high { activity[i] = pyMax(activity[i], confidence) } }
            for onset in [event.start] + event.articulationOnsets {
                let j = try index(onset)
                if j >= 0 { attack[j] = pyMax(attack[j], confidence) }
            }
            if low < high { release[high - 1] = pyMax(release[high - 1], confidence) }
            for region in event.unvoiced {
                let (a, b) = try indices(region.start, region.end), first = max(a, low), last = min(b, high)
                if first < last { for i in first..<last { noise[i] = true } }
            }
        }

        let peak = c.level.sorted()[Int(0.95 * Double(n))]
        let levels = c.level.map { clamp(($0 - peak + 36) / 36) }
        let back = even(0.04 / hop) >= Double(n) ? n : Int(even(0.04 / hop))
        let decay = exp(-hop / 0.055), rise = 1 - exp(-hop / 0.034), fall = 1 - exp(-hop / 0.14)
        var classes: [Int] = [], continuities: [Double] = [], lights: [Double] = []
        var light = 0.72, impulse = 0.0
        for (i, level) in levels.enumerated() {
            let hz = c.f0[i], voiced = hz > 0 && c.voicing[i] > 0.55, j = max(0, i - back)
            let shape = abs(c.centroid[i] - c.centroid[j])
            let continuity = voiced ? clamp(1 - shape / 1800 - abs(c.level[i] - c.level[j]) / 18) : 0
            continuities.append(continuity)
            let tag: String
            if activity[i] < Self.threshold { tag = "unknown" }
            else if (noise[i] || !voiced) && c.high[i] > c.low[i] - 4 { tag = "frication" }
            else if voiced && hz > 800 && c.flatness[i] < -29 && abs(c.centroid[i] - hz) < 220 { tag = "narrow tone" }
            else if voiced && c.centroid[i] < 440 && c.high[i] < c.low[i] - 24 { tag = "low resonance" }
            else { tag = voiced ? "voiced" : "unvoiced" }
            classes.append(Self.tags.firstIndex(of: tag)!)
            impulse = pyMax(attack[i], impulse * decay)
            let target = 0.69 + activity[i] * (0.18 * level + 0.09 * impulse + 0.025 * continuity - 0.035 * release[i])
            light += (target - light) * (target > light ? rise : fall)
            lights.append(pyMin(0.96, pyMax(0.65, light)))
        }
        self.times = times
        (self.levels, self.activity, self.attack, self.release, self.noise) = (levels, activity, attack, release, noise)
        (self.classes, self.continuity, self.light) = (classes, continuities, lights)
        frameRate = 1 / hop
        groove = try structure.flatMap(Self.groove)
    }

    /// The head's place on the measured beat grid and how far it moves.
    private static func groove(_ s: Structure) throws -> Groove? {
        let beats = try s.events.filter { $0.kind == "beat" }.map { event -> Double in
            guard let time = event.time else { throw EvidenceError("A beat has no time.") }
            return time
        }
        guard beats.count >= 2 else { return nil }
        let c = s.channels, local = s.tempo.local, checks = local.map(\.time), starts = s.sections.map(\.start)
        guard c.bass.count >= c.energy.count, c.drums.count >= c.energy.count else { throw EvidenceError("The musical channels disagree.") }
        let ease = 1 - exp(-s.grid / 0.55)
        var phases: [Double] = [], gains: [Double] = [], gain = 0.0
        for (i, energy) in c.energy.enumerated() {
            let t = Double(i) * s.grid, j = max(0, min(beats.count - 2, bisectRight(beats, t) - 1))
            phases.append(Double(j) + (t - beats[j]) / pyMax(0.1, beats[j + 1] - beats[j]))
            let steady = local.isEmpty ? 0.25 : local[min(local.count - 1, bisectLeft(checks, t))].confidence
            let tags = starts.isEmpty ? [:] : s.sections[max(0, bisectRight(starts, t) - 1)].tags
            let power = 0.65 * energy + 0.18 * c.bass[i] + 0.17 * c.drums[i]
            let calm = 1 - 0.55 * pyMax(tags["breakdown"] ?? 0, tags["quiet"] ?? 0)
            gain += (clamp(power * (0.55 + steady) * calm) - gain) * ease
            gains.append(gain)
        }
        return Groove(grid: s.grid, phases: phases, gains: gains)
    }
}

/// The voice from the shared musical evidence, resampled to the face's clock:
/// `app.evidence_for_visor`.
public struct SharedVoice: Decodable, Sendable {
    let stepUs, offsetUs, durationUs: Double
    let intensity, activity: [Double]

    public func measured() throws -> (levels: [Double], strengths: [Double]) {
        guard !intensity.isEmpty, !activity.isEmpty, stepUs >= 1, abs(offsetUs) <= 86_400e6,
              (0...86_400e6).contains(durationUs) else {
            throw EvidenceError("The musical evidence is incomplete.")
        }
        let interval = 1e6 / VoiceMeasure.frameRate
        let clock = (0..<Int((durationUs / interval).rounded(.up))).map { Double($0) * interval }
        return (resample(intensity, clock), resample(activity, clock))
    }

    /// `numpy.interp` on an even grid, zero outside it. Its arm64 build fuses the last step.
    private func resample(_ values: [Double], _ clock: [Double]) -> [Double] {
        clock.map { x in
            let at = { (i: Int) in Double(i) * stepUs + offsetUs }
            var j = Int(((x - offsetUs) / stepUs).rounded(.down))
            while j + 1 < values.count, at(j + 1) <= x { j += 1 }
            while j >= 0, at(j) > x { j -= 1 }
            guard j >= 0, j < values.count, x <= at(values.count - 1) else { return 0 }
            if at(j) == x || j == values.count - 1 { return values[j] }
            return values[j].addingProduct((values[j + 1] - values[j]) / (at(j + 1) - at(j)), x - at(j))
        }
    }
}
