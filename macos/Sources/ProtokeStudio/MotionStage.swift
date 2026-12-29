import Foundation
import ProtokeComposition
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// *Motion & light* for the native renderers: one effect of the stage (`motion.wgsl`) and the curves it follows.
///
/// Without the director it works on the artwork. With it, it works on everything behind the character and the lyrics,
/// and lettering in the artwork stays still. Preview and export read the same curves.
struct MotionStage {
    let score: PerformanceScore, effect: PyDict

    /// How far past its usual reach the picture goes, from 0 to 1.
    static func absurdity(_ settings: PyDict) -> Double { Look.fraction(settings["directorAbsurdity"], 0) }

    /// What somebody has turned on. Under a director it takes a choice of its own, so older songs keep their picture.
    private struct Choice {
        let bends, lights, hue, strobe, spectrum: Bool, controls: PyDict?
        init(_ settings: PyDict, isDirected: Bool) {
            let isOn = settings.text("visualMode") == "party" && (!isDirected || settings.flag("directorMotion")), controls = settings["motionControls"]?.dictValue.flatMap { $0.isEmpty ? nil : $0 }
            func has(_ name: String) -> Bool { isOn && (controls.map { $0.flag(name) } ?? true) }
            (bends, lights, hue, strobe) = (has("frame"), has("lights"), has("hue"), isOn && settings.flag("extremeMode"))
            (spectrum, self.controls) = (strobe && settings.text("waveform", "off") != "off", controls)
        }
    }

    /// Whether a look needs the effect. Light and hue alone are drawn with the artwork, as before.
    static func isNeeded(_ settings: PyDict, isDirected: Bool) -> Bool {
        let choice = Choice(settings, isDirected: isDirected)
        return choice.bends || choice.strobe || isDirected && (choice.lights || choice.hue) || absurdity(settings) > 0
    }

    /// - keeps: the stage knows where the artwork's lettering is.
    init?(_ analysis: MusicAnalysis?, _ settings: PyDict, duration: Double, seed: UInt64, isDirected: Bool, keeps: Bool) {
        guard let analysis, let last = analysis.strength.last, last.level.isFinite, Self.isNeeded(settings, isDirected: isDirected) else { return nil }
        let choice = Choice(settings, isDirected: isDirected), controls = choice.controls, wild = Self.absurdity(settings)
        let count = max(1, Int((duration * 60).rounded(.up)) + 1), strength = analysis.strength, step = strength.count > 1 ? 1 / strength[1].time : 60
        let level = (0..<count).map { pyRound(strength[min(strength.count - 1, pyRoundInt(Double($0) * step / 60))].level, 3) }
        var tracks: [String: [Double]] = [:], values: [String: Double] = [:]

        // Silence is still. As soon as the song plays the picture bends fully: mixing a bent and a still one would show both.
        let plays = level.map { ScoreNumbers.smoothstep(0.02, 0.35, $0) }
        let amount = choice.bends ? controls?.number("frameStrength", 1) ?? 1 : 0
        if amount > 0 || wild > 0 {
            let whole = analysis.motion ?? PartyMotion(strength: strength.map { ($0.time, $0.level) }, beats: analysis.beats)
            let names = controls.map { $0["enabled"]?.listValue?.compactMap(\.string) ?? [] }
            // Absurdity alone brings the broad movements. A tape slip is for somebody to choose.
            let plan = choice.bends ? whole.select(settings.text("partyEffect", "shuffle"), seed: seed, enabled: names, speed: controls?.number("frameSpeed", 1) ?? 1)
                : whole.select("shuffle", seed: seed, enabled: ["bounce", "bloom", "roll", "wave", "stretch"], speed: 1)
            let curves = plan.curves(count, origin: analysis.origin, intensity: (choice.bends ? amount : 1) * (choice.strobe ? 1.22 : 1))
            for (name, curve) in curves where curve.contains(where: { $0 != 0 }) { tracks[name] = ["front", "slipAt"].contains(name) ? curve : zip(curve, plays).map { $0 * $1 } }
        }
        var beat = -1
        let beats = analysis.beats, offset = analysis.beatOffset
        if choice.lights {
            let speed = controls?.number("lightsSpeed", 1) ?? 1, much = (controls?.number("lightsStrength", 1) ?? 1) * 0.18 * (choice.strobe ? 1.35 : 1)
            tracks["light"] = (0..<count).map { frame in
                let time = Double(frame) / 60
                while beat + 1 < beats.count, beats[beat + 1] <= time { beat += 1 }
                let phase = beat < 0 ? time * 2 : Double(offset + beat) + (time - beats[beat]) / max(0.24, beat + 1 < beats.count ? beats[beat + 1] - beats[beat] : 0.5)
                return level[frame] * (0.38 + 0.31 * (1 + cos(2 * Double.pi * phase * speed))) * much
            }
            for (name, part) in zip(["tintR", "tintG", "tintB"], Self.colour(settings["accent"])) { values[name] = part }
        }
        if choice.hue {
            let much = controls?.number("hueStrength", 1) ?? 1, turn = (choice.strobe ? 83.0 : 57) * (controls?.number("hueSpeed", 1) ?? 1)
            var next = 0
            tracks["hue"] = (0..<count).map { frame in
                while next < beats.count, Int((beats[next] * 60).rounded(.up)) <= frame { next += 1 }
                return (Double(next + offset) * turn).truncatingRemainder(dividingBy: 360) * Double.pi / 180 * much
            }
            values["hueBy"] = (choice.strobe ? 0.78 : 0.34) * much
        }
        if choice.strobe {
            var flash = [Double](repeating: -0.035, count: count)
            for time in beats {
                let frame = Int((time * 60).rounded(.up))
                if frame < count, level[frame] > 0.3 { for i in frame..<min(count, frame + 3) { flash[i] = 0.20 } }
            }
            (tracks["flash"], values["strobe"]) = (flash, 1)
        }
        if choice.spectrum, let width = analysis.bands.first?.count, width >= 6 {
            values["spectrum"] = 0.34
            for part in 0..<6 {
                let bands = part * width / 6..<(part + 1) * width / 6
                var held = 0.0
                tracks["band\(part)"] = (0..<count).map { frame in
                    let row = analysis.bands[min(analysis.bands.count - 1, Int(Double(frame) / 60 * Equaliser.fps))]   // hundredths
                    held += (bands.reduce(0) { $0 + row[$1] } / (100 * Double(bands.count)) - held) * 0.12
                    return min(1, max(0, held))
                }
            }
        }
        if choice.hue || choice.strobe || choice.spectrum { tracks["level"] = level }
        guard !tracks.isEmpty else { return nil }
        if keeps { values["keep"] = 1 }
        score = PerformanceScore(rate: 60, count: count, seed: Int(seed % 100_000), tracks: tracks.mapValues { $0.map(Float.init) }, events: [:])
        var row = PyDict([("effect", "motion"), ("values", .dict(PyDict(values.keys.sorted().map { ($0, .float(pyRound(values[$0]!, 5))) }))), ("tracks", .dict(PyDict(tracks.keys.sorted().map { ($0, .str($0)) })))])
        if wild > 0 { row["scale"] = .dict(PyDict([("size", .float(pyRound(choice.bends ? 1 + 4 * wild : 5 * wild, 4)))])) }
        effect = row
    }

    private static func colour(_ value: PyValue?) -> [Double] {
        let hex = Array(PreparedState.hex(value))
        return [0, 2, 4].map { Double(Int(String(hex[$0..<$0 + 2]), radix: 16)!) / 255 }
    }

    /// What decides the curves, so that turning anything else makes none again.
    static func key(_ settings: PyDict, isDirected: Bool, keeps: Bool) -> String {
        let used = ["visualMode", "motionControls", "partyEffect", "extremeMode", "waveform", "accent", "directorMotion", "directorAbsurdity"]
        return String(decoding: PyValue.list(used.map { settings[$0] ?? .none } + [.bool(isDirected), .bool(keeps)]).dumped(), as: UTF8.self)
    }
}

/// The director's effects as somebody has them on screen: which are drawn, how strongly, and how absurdly.
/// They change the recipe alone. The plan and the score stay.
enum EffectChoices {
    /// The name of each choice, the effects of the stage behind it, and which of their values it makes stronger.
    static let parts: KeyValuePairs<String, KeyValuePairs<String, [String]>> = [
        "ribbons": ["ribbons": ["gain"]], "bars": ["towers": ["gain"]], "backdrop": ["velvet": ["wash"]], "glow": ["bloom": ["amount"]],
        "lamps": ["window": ["warm"]], "subjects": ["illustration": movement], "sky": ["fountains": ["gain"], "atmosphere": ["flash"]],
        "snow": ["motes": ["amount"]], "haze": ["atmosphere": ["mist", "cool"]],
    ]
    private static let movement = (0..<2).flatMap { i in ["bounce", "lean", "zoom", "elastic"].map { "\($0)\(i)" } }
    /// Effects something else needs. Turned off, they give nothing but stay.
    private static let kept: Set<String> = ["illustration", "atmosphere"]
    /// How much further each value goes at full absurdity.
    private static let wild: [String: [String: Double]] = [
        "ribbons": ["energy": 1.2, "arch": 2, "lean": 1.5, "pitch": 1.6], "towers": ["barHeight": 1.5, "maxReach": 1.8], "bloom": ["amount": 0.8], "motes": ["size": 1.6, "share": 1.2],
        "illustration": Dictionary(uniqueKeysWithValues: movement.map { ($0, $0.hasPrefix("elastic") ? 3 : $0.hasPrefix("bounce") ? 6 : 5) }),
    ]

    /// Only names and numbers it knows.
    static func normalised(_ value: PyValue?) -> PyValue {
        let known = value?.dictValue ?? PyDict()
        return .dict(PyDict(parts.compactMap { name, _ in
            guard let row = known[name], row.dictValue != nil else { return nil }
            return (name, .dict(PyDict([("on", .bool(row["on"]?.truth ?? true)), ("amount", .float(Look.fraction(row["amount"], 1, 0, 2)))])))
        }))
    }

    static func apply(_ settings: PyDict, to effects: [PyValue]) -> [PyValue] {
        let choices = settings["directorEffects"], absurdity = MotionStage.absurdity(settings)
        return effects.compactMap { row -> PyValue? in
            guard let name = row["effect"]?.string, let effect = row.dictValue else { return row }
            var scale: [String: Double] = [:]
            for (choice, drawn) in parts {
                guard let values = drawn.first(where: { $0.key == name })?.value, let asked = choices?[choice] else { continue }
                let much = asked["on"]?.truth == false ? 0 : asked["amount"]?.number ?? 1
                if much == 0, !kept.contains(name) { return nil }
                if much != 1 { for value in values { scale[value] = much } }
            }
            if absurdity > 0 { for (value, more) in wild[name] ?? [:] { scale[value, default: 1] *= 1 + more * absurdity } }
            guard !scale.isEmpty else { return row }
            return .dict(effect.with(("scale", .dict(PyDict(scale.keys.sorted().map { ($0, .float(pyRound(scale[$0]!, 4))) })))))
        }
    }
}

extension Composer {
    /// Adds *Motion & light* and the director's choices to a recipe.
    func addMotion(to recipe: inout PyDict, _ analysis: MusicAnalysis?) throws {
        let settings = song.settings, isDirected = settings.flag("director"), isStaged = recipe["stage"] != nil, hasArtwork = recipe["stage"]?["art"]?.truthy == true
        let key = "\(MotionStage.key(settings, isDirected: isDirected, keeps: hasArtwork)) \(song.colourSeed)"
        if motion?.key != key { motion = (key, try MotionStage(analysis, settings, duration: song.duration, seed: song.colourSeed, isDirected: isDirected, keeps: hasArtwork).map { ($0.effect, try keep($0.score)) }) }
        guard let (effect, path) = motion?.made ?? nil else { return }
        var row = effect
        if isStaged, var stage = recipe["stage"]?.dictValue, var effects = stage["effects"]?.listValue {
            // Behind the character, and before the light spills over.
            row["score"] = .str(path)
            effects.insert(.dict(row), at: effects.firstIndex { ["cast", "bloom"].contains($0["effect"]?.string) } ?? effects.count)
            stage["effects"] = .list(effects)
            recipe["stage"] = .dict(stage)
            return
        }
        var effects: [PyValue] = [.dict(row)]
        if recipe["layers"]?.listValue?.contains(where: { $0["kind"] == "visor" }) == true { effects.append(.dict(PyDict([("effect", "cast")]))) }
        recipe["version"] = 2
        recipe["stage"] = .dict(PyDict([("score", .str(path)), ("effects", .list(effects)), ("colours", .list([PyValue](repeating: [1.0, 1.0, 1.0], count: 24))), ("backdrop", true)]))
    }

    /// Writes a score under a name of its content, where every preview and export finds it.
    func keep(_ score: PerformanceScore, named name: String = "motion") throws -> String {
        let place = "\(context.cache)/director/scores", data = score.data(), path = "\(place)/\(name)-\(FileIdentity.sha256(of: data).prefix(24)).json"
        if !TrackDiscovery.isFile(path) {
            try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
            try writeAtomically(data, toPath: path)
            Self.prune(place, keeping: 24)
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
        return PythonPath.resolved(path)
    }
}
