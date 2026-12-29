import Foundation
import ProtokeDirector
import ProtokeNumerics

/// What takes long to hear in a song, kept while the song is open: its hits, and the bands of each sound a bank listens to.
final class ScoreMemory {
    private var hits: [ScoreEvidence.Hit]?, heights: [String: [[Double]]] = [:]

    func hits(_ evidence: ScoreEvidence, _ ffmpeg: String?) -> [ScoreEvidence.Hit] {
        if let hits { return hits }
        let found = evidence.hits(ffmpeg: ffmpeg)
        hits = found
        return found
    }
    func heights(_ name: String, _ made: () throws -> [[Double]]) rethrows -> [[Double]] {
        if let known = heights[name] { return known }
        let found = try made()
        heights[name] = found
        return found
    }
}

/// A song as curves a performance can follow, sixty values a second from its first moment.
struct ScoreSignals {
    typealias N = ScoreNumbers
    struct Accent { let time, strength: Double, kind: Kind, isRight: Bool }
    /// A hit, a high one, or a change of the arrangement that the level confirms.
    enum Kind: Int { case hit, high, change }
    struct Lane { let id, role: String, share: Double, activity: [Double] }

    let evidence: ScoreEvidence
    let time: [Double]
    let beats: [Double], period: Double
    /// Beats since the song's first, with their fraction.
    let beat: [Double]
    let energy: [Double], levels: [ScoreEvidence.Group: [Double]]
    /// How sure the beat is here, and how much a build rises.
    let confidence, tension, fullness: [Double]
    /// Sung pitch against the singer's own middle, from -1 to 1, as far as someone sings.
    let pitch: [Double], sung: [Double]
    let accents: [Accent], lanes: [Lane], sounds: [Double]
    let sections: [PyValue]

    init(_ evidence: ScoreEvidence, seconds: Double, ffmpeg: String?, memory: ScoreMemory = ScoreMemory()) {
        self.evidence = evidence
        let clock = evidence.clock, step = evidence.step, count = max(2, pyRoundInt(seconds * N.rate)), structure = evidence.structure
        let time = (0..<count).map { Double($0) / N.rate }
        self.time = time
        func grid(_ values: [Double]) -> [Double] { interpolate(time, clock, values) }
        let happenings = structure["events"]?.listValue ?? []
        beats = happenings.filter { $0["kind"]?.string == "beat" }.compactMap { $0["time"]?.number }
        period = beats.count > 1 ? median(zip(beats.dropFirst(), beats).map { $0 - $1 }) : 0
        beat = beats.count > 1 ? interpolate(time, beats, beats.indices.map(Double.init)) : time.map { _ in 0 }
        let isRhythmic = beats.count > 1, rms = evidence.master.values["rms"]!, powers = evidence.powers()

        // Loudness within the song, weighted by the part's share of the mix: a nearly silent stem stays small.
        var levels: [ScoreEvidence.Group: [Double]] = [:]
        if isRhythmic {
            var squares = [Double](repeating: 1e-12, count: clock.count)
            for (values, trust) in powers.values where trust > 0 { for (i, v) in values.enumerated() { squares[i] += v * v } }
            let top = percentile(N.around(squares.map { $0.squareRoot() }, 0.2, step), 95)
            for (group, (values, trust)) in powers {
                let usual = max(percentile(N.around(values, 0.04, step), 95), 1e-6), share = trust > 0 ? min(1, (usual / top / 0.30).squareRoot()) : 0
                let loud = values.map { min(1.1, max(0, 1 + 20 * log10(max($0, 1e-7) / usual) / 26)) * share }
                levels[group] = N.follow(grid(loud), 0.10, 0.55).map { $0 * trust }
            }
            let decibels = N.around(rms, 0.4, step).map { 20 * log10($0 + 1e-6) }, sorted = decibels.sorted()
            let low = percentile(sorted: sorted, 8), high = percentile(sorted: sorted, 97)
            energy = N.follow(grid(decibels.map { min(1, max(0, ($0 - low) / max(high - low, 4))) }), 0.3, 0.9)
        } else {
            let scale = max(percentile(rms, 95), 1e-8)
            for (group, (values, trust)) in powers {
                let usual = max(percentile(values, 95), 1e-8), share = min(1, (usual / scale / 0.3).squareRoot())
                levels[group] = N.follow(grid(values).map { min(1, max(0, $0 / usual)) * share }, 0.10, 0.55).map { $0 * trust }
            }
            energy = N.follow(grid(rms).map { min(1, max(0, $0 / scale)) }, 0.3, 0.9)
        }
        self.levels = levels
        fullness = N.blur(energy, 24)

        let local = structure["tempo"]?["local"]?.listValue ?? []
        confidence = local.isEmpty ? time.map { _ in 0 } : interpolate(time, local.map { $0["time"]!.number! }, local.map { $0["confidence"]!.number! }, left: 0, right: 0)
        let ramp = structure["channels"]?["tension"]?.listValue?.compactMap(\.number) ?? [], coarse = structure["grid"]?.number ?? 0.05
        tension = ramp.isEmpty ? time.map { _ in 0 } : N.blur(interpolate(time, ramp.indices.map { Double($0) * coarse }, ramp), 16)

        // The voice's own pitch, only from a stem of its own.
        sung = levels[.lead]!
        var line = time.map { _ in 0.0 }
        if isRhythmic, let voice = evidence.stems.first(where: { $0.role == "vocals" }), let hertz = voice.values["pitchHz"], let sure = voice.values["pitchConfidence"] {
            let count = clock.count, raw = (0..<count).map { $0 < hertz.count ? hertz[$0] : 0 }, voiced = raw.indices.map { $0 < sure.count && sure[$0] > 0.62 && raw[$0] > 60 }
            if voiced.contains(true) {
                let shift = Double(voice.offset) / 1e6, places = zip(time, interpolate(time, clock, evidence.lag)).map { $0 + $1 - shift }
                line = N.follow(interpolate(places, clock, DirectorInputs.pitchCurve(raw, voiced, step)), 0.05, 0.12).map { $0 * 0.8 }
            }
        }
        pitch = zip(line, sung).map(*)

        // Which instruments there are, and what each is doing.
        let whole = max(1e-8, percentile(rms, 95))
        lanes = evidence.stems.filter { !["effects", "drums", "percussion"].contains($0.role) }.compactMap { source in
            let own = evidence.stem(source, "rms"), usual = percentile(own, 95)
            guard usual >= whole * 0.025 else { return nil }
            let share = min(1, (usual / whole / 0.50).squareRoot())
            return Lane(id: source.id, role: source.role, share: share, activity: N.follow(grid(own).map { min(1, max(0, $0 / max(usual, 1e-8))) }, 0.07, 0.35).map { $0 * share })
        }
        sections = structure["sections"]?.listValue ?? []
        sounds = isRhythmic ? evidence.soundPhrases.filter { $0 < seconds } : []
        accents = isRhythmic ? Self.accents(evidence, memory.hits(evidence, ffmpeg), beats, period, sections, seconds) : []
    }

    func level(_ group: ScoreEvidence.Group) -> [Double] { levels[group]! }

    /// The moments that count, no two of them closer than 360 ms. A confirmed change goes before any hit.
    private static func accents(_ evidence: ScoreEvidence, _ hits: [ScoreEvidence.Hit], _ beats: [Double], _ period: Double, _ sections: [PyValue], _ seconds: Double) -> [Accent] {
        let trust = evidence.stems.contains { ["drums", "percussion"].contains($0.role) } ? 1 : 0.6, step = evidence.step
        var found: [(time: Double, strength: Double, kind: Kind)] = []
        for hit in hits where hit.time >= -1 && hit.time < seconds {
            let weight = hit.strength * hit.confidence * trust
            if weight >= 0.19 { found.append((hit.time, weight, hit.isHigh ? .high : .hit)) }
        }
        let rms = evidence.master.values["rms"]!, bar = 4 * period
        func loud(_ from: Double, _ to: Double) -> Double {
            let a = max(0, Int(from / step)), b = min(rms.count, max(1, Int(to / step)))
            return a < b ? 20 * log10(mean(rms[a..<b]) + 1e-6) : -120
        }
        for section in sections.dropFirst() {
            guard let start = section["start"]?.number, start < seconds + 12 else { continue }
            let near = beats.min { abs($0 - start) < abs($1 - start) }!, rise = loud(start + 0.05, start + 2 * bar) - loud(start - 2 * bar, start - 0.05)
            // Needs both a change of the arrangement and a return of the level.
            guard rise >= 1.4, (section["tags"]?["drop"]?.number ?? 0) > 0.6 || rise > 3.1 else { continue }
            found.append((near, min(1, 0.62 + rise * 0.10), .change))
        }
        var chosen: [(time: Double, strength: Double, kind: Kind)] = []
        for row in found.stablySorted({ ($0.kind == .change ? 1 : 0, $0.strength) > ($1.kind == .change ? 1 : 0, $1.strength) }) where chosen.allSatisfy({ abs(row.time - $0.time) >= 0.36 }) { chosen.append(row) }
        return chosen.sorted { $0.time < $1.time }.enumerated().map { Accent(time: $1.time, strength: $1.strength, kind: $1.kind, isRight: $0 % 2 == 1) }
    }

    /// Leans one way in one section and the other way in the next.
    func phrase() -> [Double] {
        var goal = time.map { _ in 0.0 }
        for (i, section) in sections.enumerated() {
            guard let start = section["start"]?.number, let end = section["end"]?.number else { continue }
            let value = 0.34 * sin(0.8 + 1.93 * Double(i))
            for k in max(0, Int((start * N.rate).rounded(.up)))..<max(max(0, Int((start * N.rate).rounded(.up))), min(time.count, Int((end * N.rate).rounded(.up)))) { goal[k] = value }
        }
        return N.spring(goal, 2.8)
    }

    /// The pitch of one instrument against its own middle, where it is sure.
    func bend(_ id: String) -> [Double] {
        let flat = time.map { _ in 0.0 }
        guard let source = evidence.stems.first(where: { $0.id == id }), source.values["pitchHz"] != nil, source.values["pitchConfidence"] != nil else { return flat }
        let hertz = evidence.stem(source, "pitchHz"), sure = evidence.stem(source, "pitchConfidence")
        let known = hertz.indices.filter { hertz[$0] > 35 && sure[$0] >= 0.72 }
        guard known.count >= 20 else { return flat }
        let middle = median(known.map { hertz[$0] })
        var line = [Double](repeating: 0, count: hertz.count)
        for i in known { line[i] = min(1, max(-1, log2(max(hertz[i], 1) / middle) * 1.6)) }
        return N.blur(interpolate(time, evidence.clock, line), 9)
    }
}
