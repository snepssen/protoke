import Foundation
import ProtokeNumerics

/// The Auto Director's scene planner, ported from `director.py` (`plan`,
/// `plan26`, `visual_layout`, `composition_layout`). Output is the same JSON,
/// byte for byte, as the Python planner for the same inputs
/// (`scripts/director_oracle.py`).
public enum Director {
    public static let version = 3
    static let schema = "protoke.scene-plan/1"
    static let intensity: [String: Double] = ["low": 0.25, "moderate": 0.6, "high": 1.0, "maximum": 1.4]
    static let creativity: [String: Int] = ["low": 0, "moderate": 1, "high": 2, "maximum": 3]
    static let aesthetics = ["simple", "elegant", "lovely", "wild"]

    static let palettes: [String: [[[Double]]]] = [
        "simple": [[[0.07, 0.07, 0.08], [0.20, 0.21, 0.23], [0.95, 0.95, 0.95], [1.0, 0.83, 0.0]],
                   [[0.04, 0.06, 0.09], [0.16, 0.20, 0.26], [0.92, 0.94, 0.97], [0.36, 0.74, 1.0]],
                   [[0.09, 0.08, 0.07], [0.24, 0.22, 0.20], [0.96, 0.93, 0.88], [0.95, 0.42, 0.30]]],
        "elegant": [[[0.04, 0.05, 0.12], [0.12, 0.10, 0.26], [0.93, 0.86, 0.70], [0.85, 0.68, 0.33]],
                    [[0.03, 0.09, 0.08], [0.06, 0.22, 0.20], [0.90, 0.92, 0.86], [0.78, 0.70, 0.46]],
                    [[0.10, 0.03, 0.07], [0.28, 0.07, 0.16], [0.96, 0.88, 0.86], [0.86, 0.62, 0.52]]],
        "lovely": [[[0.98, 0.84, 0.88], [0.86, 0.78, 0.96], [1.0, 0.97, 0.94], [1.0, 0.55, 0.69]],
                   [[0.84, 0.94, 0.92], [0.99, 0.88, 0.78], [1.0, 0.98, 0.95], [0.98, 0.58, 0.50]],
                   [[0.88, 0.86, 1.0], [0.98, 0.86, 0.95], [1.0, 0.99, 1.0], [0.62, 0.52, 0.98]]],
        "wild": [[[0.05, 0.0, 0.10], [0.95, 0.0, 0.55], [0.0, 1.0, 0.85], [1.0, 0.95, 0.0]],
                 [[0.0, 0.02, 0.08], [0.10, 0.25, 1.0], [1.0, 0.20, 0.10], [0.65, 1.0, 0.0]],
                 [[0.08, 0.0, 0.02], [1.0, 0.30, 0.0], [0.55, 0.0, 1.0], [0.0, 0.95, 1.0]]],
    ]
    static let motifs: [String: [String]] = [
        "simple": ["none", "lines", "border-glow", "light-leak"],
        "elegant": ["bokeh", "light-leak", "border-glow", "rays-soft"],
        "lovely": ["orbs", "petals", "bokeh", "waves"],
        "wild": ["rays", "stripes", "zigzag", "rings", "grid-perspective", "shards"],
    ]
    static let drift: [String: Double] = ["simple": 0.006, "elegant": 0.012, "lovely": 0.014, "wild": 0.024]
    /// THEMES, in Python's insertion order.
    static let themes: [(String, Set<String>, String, Double)] = [
        ("winter", ["snow", "winter", "ice", "frozen", "cold", "december", "christmas", "frost"], "orbs", -0.6),
        ("fire", ["fire", "burn", "burning", "flame", "flames", "heat", "boom", "explode", "explosion"], "rays", 1.2),
        ("water", ["sea", "ocean", "water", "wave", "waves", "rain", "river", "tears", "drown"], "waves", -0.3),
        ("night", ["night", "star", "stars", "moon", "dark", "midnight", "sky"], "bokeh", -0.15),
        ("love", ["love", "heart", "kiss", "darling", "baby", "sweet"], "orbs", 0.4),
        ("city", ["city", "street", "streets", "lights", "neon", "traffic", "office", "work"], "grid-perspective", 0.0),
    ]
    static let roleDepth: [String: Double] = ["intro": 0.35, "quiet": 0.25, "flow": 0.55, "build": 0.7, "drop": 1.0,
                                              "peak": 0.9, "breakdown": 0.3, "outro": 0.3, "instrumental": 0.6]

    static func roleOf(_ section: PyValue) -> String {
        let tags = section.get("tags", .dict(PyDict()))
        for role in ["drop", "peak", "build", "breakdown", "intro", "outro", "quiet", "instrumental"]
        where tags.dictValue?.contains(role) ?? false {
            return role
        }
        return "flow"
    }

    static func lyricThemes(_ words: [PyValue]) -> [PyValue] {
        var text = Set<String>()
        for w in words {
            let lowered = (w["text"]?.string ?? "").lowercased()
            text.insert(String(lowered.unicodeScalars.filter { ("a"..."z").contains($0) }.map(Character.init)))
        }
        return themes.compactMap { name, keys, motif, fall in
            let hits = text.intersection(keys).sorted(by: PyValue.codePointOrder)
            guard !hits.isEmpty else { return nil }
            return .dict(PyDict([("theme", .str(name)), ("motif", .str(motif)), ("fall", .float(fall)),
                                 ("matched", .list(hits.prefix(6).map { .str($0) })), ("method", "keyword match")]))
        }
    }

    static func hexed(_ c: [Double]) -> String {
        c.map { String(format: "%02X", Int(255 * $0)) }.joined().prepending("#")
    }

    /// `director.plan(structure, ...)`.
    public static func plan(_ structure: PyDict, intensity intensityName: String, creativity creativityName: String,
                     aesthetic requested: String, seed: Int, words: [PyValue], acoustic: Bool, artwork: PyValue,
                     hasArtwork: Bool, reducedMotion: Bool, photosensitiveSafe: Bool = true,
                     width: PyValue, height: PyValue) throws -> PyDict {
        let aesthetic = aesthetics.contains(requested) ? requested : "elegant"
        let level = creativity[creativityName] ?? 1, depth = intensity[intensityName] ?? 0.6
        var rng = PythonRandom(seed: "\(seed):\(aesthetic):\(creativityName)")
        let paletteCount = palettes[aesthetic]!.count
        let base = rng.randrange(paletteCount)
        let found = level >= 2 ? lyricThemes(words) : []
        var pool = motifs[aesthetic]!
        if !found.isEmpty && level >= 2 { pool = found.map { $0["motif"]!.string! } + pool }
        guard let sections = structure["sections"]?.listValue else { throw DirectorError("The structure has no sections.") }
        var labels: [String] = []
        for s in sections {
            let label = try labelText(s)
            if !labels.contains(label) { labels.append(label) }
        }
        var byLabel: [String: PyDict] = [:]
        for (k, label) in labels.enumerated() {
            let motif: String
            if level == 0 {
                motif = "none"
            } else {
                let choices = level >= 2 ? pool : Array(pool.prefix(2))
                motif = level >= 2 ? choices[rng.randrange(choices.count)] : choices[k % choices.count]
            }
            let palette = level <= 1 ? base : (base + rng.randrange(paletteCount)) % paletteCount
            byLabel[label] = PyDict([("motif", .str(motif)), ("palette", .int(palette))])
        }
        let bpm: PyValue = {
            let value = structure["tempo"]?["bpm"] ?? .none
            return value.truthy ? value : .int(120)
        }()
        let subject = artwork.truthy && artwork.get("subject").truthy
        let timed = words.filter { ($0["start"]?.isNumber ?? false) && ($0["end"]?.isNumber ?? false) }
        var scenes: [PyValue] = []
        for (i, s) in sections.enumerated() {
            let role = roleOf(s)
            let label = try labelText(s)
            var look = byLabel[label]!
            if level >= 3, let repeats = s["repeats"], !repeats.isNone {
                look["variant"] = .int(sections[..<i].filter { (try? labelText($0)) == label }.count)
            }
            let energy = s.get("energy", .float(0.5))
            var camera = ["drop": "push", "peak": "orbit", "build": "creep", "breakdown": "float", "quiet": "still",
                          "intro": "float", "outro": "pull", "instrumental": "orbit"][role] ?? "drift"
            if reducedMotion { camera = "still" }
            var transition = role == "drop" && depth >= 1.0 && !reducedMotion ? "cut"
                : (role == "drop" || role == "breakdown" ? "dip" : "fade")
            if aesthetic == "elegant" && transition == "cut" { transition = "dip" }
            guard let start = s["start"]?.number, let end = s["end"]?.number else { throw DirectorError("A section has no time.") }
            let onsets = timed.filter { start <= $0["start"]!.number! && $0["start"]!.number! < end }
            let rapid = Double(onsets.count) / max(end - start, 0.001) >= 3.8
            let sustained = onsets.contains { $0["end"]!.number! - $0["start"]!.number! >= 0.7 }
            let e = energy.number!
            var scene = PyDict([
                ("index", .int(i)), ("start", s["start"]!), ("end", s["end"]!), ("label", s["label"]!),
                ("role", .str(role)), ("energy", energy),
                ("depth", .float(pyRound(min(1.0, roleDepth[role]! * (0.6 + 0.6 * e)), 3))),
            ])
            for key in look.keys { scene[key] = look[key] }
            let quiet = ["quiet", "intro", "outro", "breakdown"].contains(role)
            scene["camera"] = .str(camera)
            scene["transition"] = .dict(PyDict([("kind", .str(transition)),
                                                ("seconds", .float(transition == "cut" ? 0.0 : role == "drop" ? 0.35 : 1.2))]))
            scene["particles"] = .float(pyRound((quiet ? 0.15 : 0.5 + 0.5 * e) * (0.6 + 0.4 * Double(level) / 3), 3))
            scene["rim"] = .bool(subject)
            scene["vocalDelivery"] = .str(rapid ? "rapid" : sustained ? "sustained" : "ordinary")
            scene["typography"] = .dict(PyDict([("pitchFollow", .bool(!rapid && (role != "drop" || depth < 1.0))),
                                                ("emphasis", .float(pyRound(0.3 + 0.7 * e, 2)))]))
            scene["repeats"] = s.get("repeats")
            scenes.append(.dict(scene))
        }
        let palette = palettes[aesthetic]![base]
        let accent = palette[3]
        let inactive = zip(palette[1], palette[2]).map { 0.55 * $0 + 0.45 * $1 }
        return PyDict([
            ("schema", .str(schema)), ("version", .int(version)), ("seed", .int(seed)),
            ("controls", .dict(PyDict([("intensity", .str(intensityName)), ("creativity", .str(creativityName)),
                                       ("aesthetic", .str(aesthetic)), ("reducedMotion", .bool(reducedMotion)),
                                       ("photosensitiveSafe", .bool(photosensitiveSafe))]))),
            ("format", .dict(PyDict([("width", width), ("height", height)]))),
            ("tempo", bpm), ("background", .str(hasArtwork ? "artwork" : "procedural")),
            ("subject", .bool(subject)), ("themes", .list(found)),
            ("palette", .list(palette.map { .list($0.map { .float($0) }) })),
            ("typography", .dict(PyDict([("accent", .str(hexed(accent))),
                                         ("active", .str(hexed(aesthetic != "lovely" ? palette[2] : [1, 1, 1]))),
                                         ("inactive", .str(hexed(inactive)))]))),
            ("limits", .dict(PyDict([("maxLuminancePulsesPerSecond", 3.0),
                                     ("maxExposureStep", .float(photosensitiveSafe ? 0.12 : 0.25)),
                                     ("cameraTravel", .float(reducedMotion ? 0.0 : pyRound(drift[aesthetic]! * (0.5 + depth), 4)))]))),
            ("acoustic", .bool(acoustic)), ("scenes", .list(scenes)),
            ("inputs", .dict(PyDict([("structure", structure.get("provenance")), ("sections", .int(scenes.count))]))),
        ])
    }

    static func labelText(_ section: PyValue) throws -> String {
        guard let label = section["label"] else { throw DirectorError("A section has no label.") }
        if let text = label.string { return text }
        return String(decoding: label.dumped(), as: UTF8.self)
    }

    // MARK: Layout

    /// `visual_layout(inputs, width, height, creative, seed)`.
    static func visualLayout(_ inputs: DirectorInputs, width: Double, height: Double, creative: Int, seed: Int) -> PyDict {
        let framed = inputs.identity["cover"]?.truthy ?? false
        let lyrics = !inputs.words.isEmpty
        let face = inputs.character["enabled"]?.truthy ?? false
        if !framed {
            return PyDict([("artFrame", .none), ("lyrics", [0.10, 0.61, 0.80, 0.30]), ("visor", [0.50, 0.34, 0.50]),
                           ("choice", "procedural-reading-region")])
        }
        if !lyrics && !face {
            return PyDict([("artFrame", [0.025, 0.025, 0.95, 0.95]), ("lyrics", .none), ("visor", .none),
                           ("choice", "contained-artwork")])
        }
        if height > width {
            return PyDict([("artFrame", .list([0.07, 0.037, 0.86, .float(face ? 0.53 : 0.59)])),
                           ("lyrics", .list([0.08, .float(face ? 0.72 : 0.68), 0.84, .float(face ? 0.22 : 0.25)])),
                           ("visor", [0.50, 0.634, 0.24]), ("choice", "portrait-artwork-and-caption")])
        }
        let left = creative < 2 || pyMod(seed, 2) == 0
        let art = inputs.artwork.truthy ? inputs.artwork : .dict(PyDict())
        return PyDict([
            ("artFrame", .list([.float(left ? 0.035 : 0.395), 0.045, 0.57, 0.91])),
            ("lyrics", .list([.float(left ? 0.637 : 0.035), .float(face ? 0.48 : 0.28), 0.325, .float(face ? 0.43 : 0.57)])),
            ("visor", .list([.float(left ? 0.7995 : 0.1975), 0.255, 0.30])),
            ("choice", .str(left ? "artwork-left" : "artwork-right")),
            ("quietBand", art.get("quietBand")),
        ])
    }

    /// `composition_mode(settings, has_artwork)`.
    public static func compositionMode(_ settings: PyDict, hasArtwork: Bool) -> String {
        let selected = settings["compositionMode"]?.string ?? "legacy"
        if selected == "auto" {
            let face = settings["face"]?.truthy ?? false
            return hasArtwork ? (face ? "hybrid" : "artwork") : (face ? "protogen" : "artwork")
        }
        return selected
    }

    /// `show_face(settings, mode)`.
    static func showFace(_ settings: PyDict, _ mode: String) -> Bool {
        if let selected = settings["compositionMode"]?.string, selected == "protogen" || selected == "hybrid" {
            return settings["compositionFace"] != .bool(false)
        }
        return mode != "artwork" && (settings["face"]?.truthy ?? false)
    }

    /// `composition_layout(settings, art, words, width, height, has_artwork=...)`.
    /// - band: the top and bottom of lyrics that have a fixed place, which only this app draws.
    public static func compositionLayout(_ settings: PyDict, artwork: PyValue, hasWords: Bool, width: Double,
                                         height: Double, hasArtwork: Bool, band: (top: Double, bottom: Double)? = nil) -> PyDict {
        let mode = compositionMode(settings, hasArtwork: hasArtwork)
        let canvas: [PyValue] = [0.0, 0.0, 1.0, 1.0]
        let foreground = artwork.truthy ? artwork : .dict(PyDict())
        let showArt = hasArtwork && mode != "protogen"
        var frame: PyValue = showArt ? .list(canvas) : .none
        var framing = settings["artworkFraming"]?.string ?? "auto"
        let source = foreground["source"]
        func sourceRatio(_ source: PyValue) -> Double {
            (source["width"]!.number! / source["height"]!.number!) / (width / height)
        }
        if framing == "auto" {
            let ratio = (source?.truthy ?? false) ? sourceRatio(source!) : 1.0
            framing = abs(log(ratio)) <= 0.018 ? "cover" : "fit"
        }
        if showArt, let source, source.truthy {
            if framing == "fit" {
                frame = .list(contain([0, 0, 1, 1], source: source, width: width, height: height).map { .float($0) })
            } else {
                let ratio = sourceRatio(source)
                if 1.0 / 16 < ratio && ratio < 16 {
                    let w = max(1.0, ratio), h = max(1.0, 1 / ratio)
                    frame = .list([.float((1 - w) / 2), .float((1 - h) / 2), .float(w), .float(h)])
                }
            }
        }
        let count = settings.get("lineCount", .int(2))
        let budget = band.map { $0.bottom - $0.top } ?? min(0.49, (width > height ? 0.095 : 0.063) * count.number! + 0.045)
        let center = band == nil && settings["lyricPosition"]?.string == "center"
        let textTop = band?.top ?? (center ? 0.50 - budget / 2 : 0.936 - budget)
        let caption: PyValue = hasWords ? .list([0.06, .float(textTop), 0.88, .float(budget)]) : .none

        var visor: PyValue = .none
        if showFace(settings, mode) {
            let location = settings["facePlacement"]?.string ?? "upper"
            let hybrid = mode == "hybrid" && showArt
            let limit: PyValue = .float(width > height ? (hybrid ? 0.52 : 1.05) : (hybrid ? 0.62 : 0.95))
            let scale = pyMin(limit, settings.get("faceScale", .float(0.62)))
            let s = scale.number!
            var faceY = (["upper": 0.39, "center": 0.49, "lower": 0.62] as [String: Double])[location] ?? 0.39
            if hybrid { faceY = (["upper": 0.30, "center": 0.43, "lower": 0.56] as [String: Double])[location] ?? 0.30 }
            let vertical = min(width, height * 1.35) / height * s * 0.34
            // Lyrics placed by hand in the upper half leave the face where it was put.
            if !caption.isNone, band == nil || textTop > 0.5 { faceY = center ? 0.23 : min(faceY, textTop - vertical - 0.025) }
            faceY = max(vertical + 0.018, faceY)
            var x = 0.5
            if hybrid {
                x = hybridSide(settings, foreground, frame.listValue!.map { $0.number! }, faceY,
                               min(width, height * 1.35) / width * s * 0.5, vertical)
            }
            visor = .list([.float(x), .float(faceY), scale])
        }
        return PyDict([("composition", .str(mode)), ("framing", .str(framing)), ("artFrame", frame),
                       ("lyrics", caption), ("visor", visor), ("lineCount", count)])
    }

    static func hybridSide(_ settings: PyDict, _ art: PyValue, _ frame: [Double], _ y: Double,
                           _ halfWidth: Double, _ halfHeight: Double) -> Double {
        let side = settings["compositionSide"]?.string ?? "auto"
        let candidates = [0.265, 0.735]
        if side == "left" || side == "right" { return candidates[side == "right" ? 1 : 0] }
        let (a, b, w, h) = (frame[0], frame[1], frame[2], frame[3])
        var subjects = (art["faces"]?.listValue ?? []) + (art["salient"]?.listValue ?? [])
        for polygon in art["protection"]?["text"]?.listValue ?? [] {
            let points = polygon.listValue!.map { ($0.listValue![0].number!, $0.listValue![1].number!) }
            let xs = points.map(\.0), ys = points.map(\.1)
            subjects.append(.list([.float(xs.min()!), .float(ys.min()!), .float(xs.max()! - xs.min()!),
                                   .float(ys.max()! - ys.min()!), 1.0]))
        }
        func overlap(_ x: Double) -> Double {
            pySum(subjects.map { subject in
                let v = subject.listValue!.map { $0.number! }
                let (u, vv, pw, ph, strength) = (v[0], v[1], v[2], v[3], v[4])
                return strength * max(0.0, min(x + halfWidth, a + (u + pw) * w) - max(x - halfWidth, a + u * w))
                    * max(0.0, min(y + halfHeight, b + (vv + ph) * h) - max(y - halfHeight, b + vv * h))
            })
        }
        // min(reversed(candidates), key=overlap): the right side wins ties.
        return overlap(candidates[0]) < overlap(candidates[1]) ? candidates[0] : candidates[1]
    }

    static func contain(_ frame: [Double], source: PyValue, width: Double, height: Double) -> [Double] {
        let (x, y, w, h) = (frame[0], frame[1], frame[2], frame[3])
        let ratio = (source["width"]!.number! / source["height"]!.number!) / (width / height)
        let dw = min(w, h * ratio), dh = min(h, w / ratio)
        return [x + (w - dw) / 2, y + (h - dh) / 2, dw, dh]
    }

    /// `static_plan(layout)`.
    public static func staticPlan(_ layout: PyDict) -> PyDict {
        PyDict([("schema", "protoke.scene-plan/2"), ("version", 2), ("seed", 0), ("layout", .dict(layout)), ("still", true)])
    }

    // MARK: plan26

    public struct Controls: Sendable {
        public var intensity = "moderate", creativity = "high", aesthetic = "elegant"
        public var seed = 1
        public var profile = "cinematic"
        public var reducedMotion = false, reducedFlashing = true
        public var artwork = "protect", pitch = "subtle"
        /// "e58" scenes perform on a stage of light (`DirectorPerformance`). "e54" ones move and light the whole picture (`DirectorStage`).
        /// "e27" ones stay as Python draws them.
        public var generation = "e27"
        /// For "e58": the look, the dance, what each bank of bars listens to, how the subjects of a picture move, and how much is drawn.
        public var look = "auto", dance = "automatic", banks = ["master", "master"], subjects = "independent", tier = "full"
        public var width: PyValue = 1920, height: PyValue = 1080
        public var locks: [PyValue] = []
        public init() {}
    }

    /// `plan26(inputs, ...)`: sections, reading layout and character intent on the master clock.
    public static func plan26(_ inputs: DirectorInputs, _ c: Controls, previous: PyDict? = nil,
                              composition: PyDict? = nil) throws -> PyDict {
        guard let creative = creativity[c.creativity] else { throw DirectorError("KeyError: '\(c.creativity)'") }
        guard let depth = intensity[c.intensity] else { throw DirectorError("KeyError: '\(c.intensity)'") }
        let structure = inputs.structure
        var result = try plan(structure, intensity: c.intensity, creativity: c.creativity, aesthetic: c.aesthetic,
                              seed: c.seed, words: inputs.words, acoustic: inputs.acoustic, artwork: inputs.artwork,
                              hasArtwork: inputs.identity["cover"]?.truthy ?? false, reducedMotion: c.reducedMotion,
                              width: c.width, height: c.height)
        result["schema"] = .str(DirectorInputs.planSchema)
        result["version"] = .int(composition != nil ? 2 : 1)
        var controls = result["controls"]!.dictValue!
        controls["profile"] = .str(c.profile)
        controls["reducedFlashing"] = .bool(c.reducedFlashing)
        controls["artwork"] = .str(c.artwork)
        controls["pitch"] = .str(c.pitch)
        controls["locks"] = .list(c.locks)
        result["controls"] = .dict(controls)
        let width = c.width.number!, height = c.height.number!
        result["layout"] = .dict(composition ?? visualLayout(inputs, width: width, height: height, creative: creative, seed: c.seed))
        if let composition {
            result["background"] = .str(composition["artFrame"]?.isNone == false ? "artwork" : "procedural")
            var typography = result["typography"]!.dictValue!
            typography["active"] = "#FFFFFF"
            typography["inactive"] = "#E9EBF3"
            result["typography"] = .dict(typography)
        }
        result["inputs"] = .dict(try inputs.metadata())
        let starts = inputs.phrases.map { $0["start"]!.number! }
        let sections = structure["sections"]!.listValue!
        var active = result["scenes"]!.listValue!.map { $0.dictValue! }
        for i in active.indices {
            var scene = active[i]
            let a = scene["start"]!.number!, b = scene["end"]!.number!
            let source = sections[i]
            let lo = bisectLeft(starts, a), hi = bisectLeft(starts, b)
            let phrases = lo < hi ? Array(inputs.phrases[lo..<hi]) : []
            let rapid = !phrases.isEmpty
                && Double(phrases.filter { $0["density"]!.number! >= 4.3 }.count) / Double(phrases.count) >= 0.42
            let role = scene["role"]!.string!
            let quiet = ["intro", "quiet", "outro", "breakdown"].contains(role)
            let trust = min(1.0, 0.52 * source.get("novelty", 0.2).number! + 0.48 * source.get("rhythmicConfidence", 0.35).number!)
            if i > 0 && trust < 0.24 && !["drop", "build", "outro"].contains(role) {
                scene["motif"] = active[i - 1]["motif"]
                scene["palette"] = active[i - 1]["palette"]
            }
            if role == "flow" && creative >= 2 && i > 0 && source.get("bpm").truthy && sections[i - 1].get("bpm").truthy {
                let before = sections[i - 1]["bpm"]!.number!
                if abs(before - source["bpm"]!.number!) / before > 0.16 && trust >= 0.29 { scene["camera"] = "creep" }
            }
            let travel = c.reducedMotion ? 0.0 : (quiet ? 0.42 : rapid ? 0.69 : 1.0)
            let sceneDepth = scene["depth"]!.number!
            scene["budget"] = .dict(PyDict([
                ("camera", .float(pyRound(travel, 3))),
                ("atmosphere", .float(pyRound(0.3 + 0.44 * sceneDepth, 3))),
                ("lyric", .float(rapid || c.reducedMotion ? 0.0 : (quiet ? 0.62 : 0.9))),
                ("light", .float(pyRound((quiet ? 0.39 : 0.75) * (0.58 + 0.42 * sceneDepth), 3))),
            ]))
            scene["transition"] = .dict(PyDict([("kind", "fade"), ("seconds", .float(min(1.7, max(0.55, 0.18 * (b - a)))))]))
            scene["evidence"] = .dict(PyDict([("change", .float(pyRound(trust, 3))), ("tempo", source.get("bpm")),
                                              ("arrangement", source.get("arrangement", .dict(PyDict()))),
                                              ("rapidReading", .bool(rapid))]))
            let gaze = (rapid ? 0.27 : 0.46) * sin(Double(c.seed) * 0.735 + Double(i) * 1.014)
            scene["character"] = .dict(PyDict([
                ("gaze", .float(pyRound(gaze, 4))),
                ("movement", .float(pyRound((quiet ? 0.44 : 0.72 + 0.19 * sceneDepth) * (0.65 + 0.25 * depth), 4))),
                ("light", .float(pyRound(0.76 + 0.18 * sceneDepth, 4))),
            ]))
            var typography = scene["typography"]!.dictValue!
            typography["pitchFollow"] = .bool(scene["budget"]!["lyric"]!.truthy && c.pitch != "off")
            scene["typography"] = .dict(typography)
            active[i] = scene
        }
        if !active.isEmpty { active[active.count - 1]["end"] = structure["duration"]! }
        if let previous, !previous.isEmpty {
            let lockNames = c.locks.compactMap(\.string)
            let previousScenes = previous["scenes"]?.listValue?.map { $0.dictValue! } ?? []
            if lockNames.contains("palette") && pyEquals(previous["controls"]?["aesthetic"] ?? .none, .str(c.aesthetic)) {
                for field in ["palette", "typography"] { result[field] = previous[field] }
                for (k, b) in previousScenes.enumerated() where k < active.count { active[k]["palette"] = b["palette"] }
            }
            if lockNames.contains("layout") && pyEquals(previous.get("format"), result["format"]!)
                && (composition == nil || pyEquals(.dict(composition!), previous.get("layout"))) {
                result["layout"] = previous["layout"]
            }
            if lockNames.contains("character") {
                for (k, b) in previousScenes.enumerated() where k < active.count { active[k]["character"] = b["character"] }
            }
        }
        result["scenes"] = .list(active.map { .dict($0) })
        if c.generation == "e54", composition != nil { try addStage(to: &result, sections, c) }
        if c.generation == "e58", composition != nil { addPerformance(to: &result, structure, sections, c, words: inputs.words, previous: previous) }
        if c.reducedFlashing {
            var limits = result["limits"]!.dictValue!
            limits["maxLuminancePulsesPerSecond"] = 1.65
            limits["maxExposureStep"] = 0.06
            result["limits"] = .dict(limits)
        }
        return result
    }

    /// `summary(plan)`, the one-line log description.
    public static func summary(_ p: PyDict) -> String {
        var roles: [String: Int] = [:]
        let scenes = p["scenes"]?.listValue ?? []
        for s in scenes { roles[s["role"]!.string!, default: 0] += 1 }
        let ordered = roles.keys.sorted(by: PyValue.codePointOrder).map { "\(roles[$0]!) \($0)" }.joined(separator: ", ")
        let c = p["controls"]!
        var text = "\(scenes.count) scenes (\(ordered)); \(c["aesthetic"]!.string!), intensity \(c["intensity"]!.string!), "
            + "creativity \(c["creativity"]!.string!), seed \(p["seed"]!.number.map { String(Int($0)) } ?? "")"
        if let themes = p["themes"]?.listValue, !themes.isEmpty {
            text += "; lyric themes: " + themes.map { $0["theme"]!.string! }.joined(separator: ", ") + " (keyword match)"
        }
        return text
    }
}

/// `bisect.bisect_left` on a list Python assumes sorted.
func bisectLeft(_ list: [Double], _ x: Double) -> Int {
    var lo = 0, hi = list.count
    while lo < hi {
        let mid = (lo + hi) / 2
        if list[mid] < x { lo = mid + 1 } else { hi = mid }
    }
    return lo
}

/// Python's `==`: numbers compare by value across bool, int and float, and
/// dicts compare without regard to key order.
func pyEquals(_ a: PyValue, _ b: PyValue) -> Bool {
    if let x = a.number, let y = b.number { return x == y }
    switch (a, b) {
    case (.none, .none): return true
    case let (.str(x), .str(y)): return x == y
    case let (.list(x), .list(y)): return x.count == y.count && zip(x, y).allSatisfy(pyEquals)
    case let (.dict(x), .dict(y)):
        return x.count == y.count && x.keys.allSatisfy { key in y[key].map { pyEquals(x[key]!, $0) } ?? false }
    default: return false
    }
}

/// Python's `%` for ints: the result takes the divisor's sign.
func pyMod(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }

private extension String {
    func prepending(_ prefix: String) -> String { prefix + self }
}
