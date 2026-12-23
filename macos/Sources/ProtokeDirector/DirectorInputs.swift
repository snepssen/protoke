import Foundation
import ProtokeNumerics
import ProtokeProject

/// `director_inputs.Inputs`: the read-only evidence a plan is made from.
public struct DirectorInputs: Sendable {
    public static let schema = "protoke.director-input/1"
    public static let snapshotSchema = "protoke.director-snapshot/1"
    public static let planSchema = "protoke.scene-plan/2"

    public let structure: PyDict
    public let words: [PyValue]
    public let artwork: PyValue
    public let character: PyDict
    public let identity: PyDict
    public let phrases: [PyDict]
    public let acoustic: Bool

    /// `Inputs.from_analysis(structure, words, artwork, character, native, identity_data)`.
    public static func fromAnalysis(structure raw: PyDict, words: [PyValue], artwork: PyValue = .none,
                                    character: PyDict = PyDict(), native: PyDict = PyDict(),
                                    identity: PyDict = PyDict()) throws -> DirectorInputs {
        guard var channels = raw["channels"]?.dictValue else { throw DirectorError("The structure has no channels.") }
        var methods = raw["methods"]?.dictValue ?? PyDict()
        guard let duration = raw["duration"]?.number else { throw DirectorError("The structure has no duration.") }
        let enhanced = try nativePitch(native, raw)
        let phrases = Self.phrases(words, duration)
        if let enhanced {
            guard let grid = raw["grid"]?.number, let energy = channels["energy"]?.listValue else {
                throw DirectorError("The structure has no grid.")
            }
            var occupancy = [Double](repeating: 0, count: energy.count)
            for (i, _) in occupancy.enumerated() {
                let t = Double(i) * grid
                for row in phrases where t >= row["start"]!.number! - 0.075 && t <= row["end"]!.number! + 0.075 {
                    occupancy[i] = 1
                }
            }
            let activity = enhanced["vocalActivity"]!.listValue!.map { $0.number! }
            var masks = zip(activity, occupancy).map { $0 * (1 - $1) }
            if let unlabelled = channels["unlabelledVocal"], !unlabelled.isNone {
                masks = zip(masks, unlabelled.listValue!.map { $0.number! }).map { numpyMaximum($0, $1) }
            }
            channels.update(enhanced)
            channels["unlabelledVocal"] = .list(masks.map { .float(min(max($0, 0), 1)) })
            methods["vocalPitch"] = "qualified lead F0, local register and isolated octave guard"
            methods["unlabelledVocal"] = "lead activity outside timed phrases; identity unresolved"
        }
        if enhanced == nil, !channels.contains("unlabelledVocal"), let activity = channels["vocalActivity"], phrases.isEmpty {
            channels["unlabelledVocal"] = .list(activity.listValue ?? [])
            methods["unlabelledVocal"] = "aligned vocal stem activity; identity unresolved"
        }
        var structure = raw
        structure["channels"] = .dict(channels)
        structure["methods"] = .dict(methods)
        let provenanceAcoustic = raw["provenance"]?["acoustic"]?.truthy ?? false
        return DirectorInputs(structure: structure, words: words, artwork: artwork, character: character,
                              identity: identity, phrases: phrases,
                              acoustic: enhanced != nil || channels.contains("unlabelledVocal") || provenanceAcoustic)
    }

    /// `Inputs.metadata()`.
    public func metadata() throws -> PyDict {
        PyDict([
            ("schema", .str(Self.schema)), ("clock", "master microseconds at render boundary"),
            ("keys", .dict(identity)),
            ("stems", structure["provenance"]?["sources"] ?? .list([])),
            ("pitch", structure["methods"]?["vocalPitch"] ?? .none),
            ("phrases", .int(phrases.count)),
            ("analysisSHA256", .str(try Self.identity(.dict(structure)))),
        ])
    }

    /// `director_inputs.identity`: SHA-256 of the sorted, compact, ASCII JSON.
    public static func identity(_ value: PyValue) throws -> String {
        FileIdentity.sha256(of: try value.canonical())
    }

    // MARK: Phrases

    /// `_phrases(words, duration)` with `lyrics_engine.group_lines(max_chars=36, max_words=9, gap_break=.46)`.
    static func phrases(_ words: [PyValue], _ duration: Double) -> [PyDict] {
        let timed = words.filter { word in
            guard word.get("timing_reliable", .bool(true)).truthy,
                  let start = word["start"], !start.isNone, let s = start.number,
                  let e = word["end"]?.number else { return false }
            return 0 <= s && s < e && e <= duration + 0.001
        }
        var lines: [[PyValue]] = [], current: [PyValue] = []
        func text(_ w: PyValue) -> String { w["text"]?.string ?? "" }
        for w in timed {
            if let last = current.last {
                let gap = w["start"]!.number! - last["end"]!.number!
                let joined = current.map(text).joined(separator: " ") + " " + text(w)
                if gap > 0.46 || joined.unicodeScalars.count > 36 || current.count >= 9 {
                    lines.append(current)
                    current = []
                }
            }
            current.append(w)
        }
        if !current.isEmpty { lines.append(current) }
        return lines.map { line in
            let start = line.first!["start"]!.number!, end = line.last!["end"]!.number!
            let hold = line.map { $0["end"]!.number! - $0["start"]!.number! }.max()!
            return PyDict([
                ("start", .float(pyRound(start, 4))), ("end", .float(pyRound(end, 4))),
                ("density", .float(pyRound(Double(line.count) / max(0.18, end - start), 2))),
                ("hold", .float(pyRound(hold, 3))),
            ])
        }
    }

    // MARK: Lead pitch

    /// `native_pitch(native, structure)`: lead F0 on the master grid.
    static func nativePitch(_ native: PyDict, _ structure: PyDict) throws -> PyDict? {
        guard native["lane"]?.string == "lead", let trajectory = native["trajectory"]?.listValue, !trajectory.isEmpty,
              let rate = native["rate"]?.number else { return nil }
        guard let grid = structure["grid"]?.number,
              let count = structure["channels"]?["energy"]?.listValue?.count else { return nil }
        func field(_ v: PyValue, _ key: String) -> PyValue {
            let value = v.get(key)
            return value.truthy ? value : .int(0)      // `v.get(key) or 0`
        }
        let positions = trajectory.map { $0["sample"]!.number! / rate }
        let raw = trajectory.map { field($0, "pitchHz").number! }
        let strengths = trajectory.map { field($0, "pitchStrength").number! }
        let n = positions.count
        var ix = [Int](repeating: 0, count: count)
        var observed = [Bool](repeating: false, count: count)
        var voiced = [Bool](repeating: false, count: count)
        let reach = max(0.035, grid)
        for i in 0..<count {
            let t = Double(i) * grid
            var lo = 0, hi = n
            while lo < hi { let mid = (lo + hi) / 2; if positions[mid] < t { lo = mid + 1 } else { hi = mid } }
            let after = min(lo, n - 1), before = max(after - 1, 0)
            let j = abs(positions[before] - t) < abs(positions[after] - t) ? before : after
            ix[i] = j
            observed[i] = abs(positions[j] - t) <= reach
            voiced[i] = observed[i] && strengths[j] >= 0.58 && raw[j] >= 55 && raw[j] <= 1500
        }
        if voiced.filter({ $0 }).count < 12 { return nil }
        let pitch = pitchCurve(ix.map { raw[$0] }, voiced, grid)
        let renewal = trajectory.map { field($0, "renewal").number! }
        let noiseValues = trajectory.map { field($0, "frication") }
        let noise = noiseValues.map { $0.number! }
        // numpy keeps an all-integer array as integers.
        let integerNoise = noiseValues.allSatisfy { if case .int = $0 { true } else if case .bool = $0 { true } else { false } }
        let level = trajectory.map { $0.get("relativeLevelDB", .int(-90)).number! }
        var activity: [PyValue] = [], pulse: [PyValue] = [], frication: [PyValue] = []
        for i in 0..<count {
            let j = ix[i]
            let on = observed[i] && (voiced[i] || noise[j] >= 0.78) && level[j] > -43
            activity.append(.float(on ? 1 : 0))
            pulse.append(.float(on ? numpyMaximum(0, renewal[j] - 0.44) : 0))
            if integerNoise {
                frication.append(.int(on ? Int(noise[j]) : 0))
            } else {
                frication.append(.float(on ? noise[j] : 0))
            }
        }
        return PyDict([("vocalPitch", .list(pitch.map { .float($0) })), ("vocalActivity", .list(activity)),
                       ("nativeRenewal", .list(pulse)), ("nativeFrication", .list(frication))])
    }

    /// `pitch_curve(raw, voiced, grid)`.
    package static func pitchCurve(_ raw: [Double], _ voiced: [Bool], _ grid: Double) -> [Double] {
        var notes = raw.map { 12 * log2(max(1, $0) / 110) }
        for i in notes.indices where !voiced[i] { notes[i] = .nan }
        let radius = max(2, pyRoundInt(0.18 / grid))
        for i in notes.indices where voiced[i] {
            let flank = notes[max(0, i - radius)..<min(notes.count, i + radius + 1)].filter(\.isFinite)
            if flank.count >= 3 {
                let delta = notes[i] - median(flank)
                if 10.4 < abs(delta) && abs(delta) < 14 { notes[i] -= delta < 0 ? -12 : 12 }
            }
        }
        let broad = median(notes.filter(\.isFinite))
        let window = max(2, pyRoundInt(2.4 / grid))
        var smooth = 0.0
        var out: [Double] = []
        for (i, x) in notes.enumerated() {
            let samples = notes[max(0, i - window)..<min(notes.count, i + window + 1)].filter(\.isFinite)
            let register = samples.count >= 4 ? 0.76 * median(samples) + 0.24 * broad : broad
            let target = x.isFinite ? min(max((x - register) / 7.0, -1), 1) : 0
            smooth += (target - smooth) * (1 - exp(-grid / (x.isFinite ? 0.16 : 0.28)))
            out.append(pyRound(smooth, 4))
        }
        return out
    }
}

/// `numpy.maximum`, which propagates NaN.
func numpyMaximum(_ a: Double, _ b: Double) -> Double {
    if a.isNaN || b.isNaN { return .nan }
    return max(a, b)
}
