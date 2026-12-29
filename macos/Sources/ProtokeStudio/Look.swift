import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// What the studio brings to a song: its defaults, faces and tools.
public struct StudioContext: @unchecked Sendable {
    public var defaults: PyDict
    /// The dials of a built-in or saved face, by name. Unknown names give the default face.
    public var face: (String) -> PyValue
    /// A face's own dials with missing ones filled in and all kept in range.
    public var clean: (PyValue) -> PyValue
    /// How freely the head moves in a built-in expression.
    public var motion: (String) -> Double
    public var cache: String
    public var ffmpeg: String?
    /// FFmpeg's companion that reads what a file says about itself.
    var ffprobe: String? {
        guard let ffmpeg else { return nil }
        let beside = (ffmpeg as NSString).deletingLastPathComponent + "/" + Paths.program("ffprobe")
        return FileManager.default.isExecutableFile(atPath: beside) ? beside : installedFFprobe
    }
    /// The one on `PATH`, for an FFmpeg that came without its own.
    public var installedFFprobe: String?
    /// Why the native renderer cannot be used here, if it cannot.
    public var rendererProblem: String?
    /// The native renderer, when it works here.
    public var renderer: Renderer?
    public struct Renderer: Sendable {
        public let tool: String, isMetal: Bool
        /// Whether it writes a video itself. FFmpeg encodes its frames otherwise.
        public let encodes: Bool
        /// Whether the processor draws in place of a graphics card.
        public let isSoftware: Bool
        public init(tool: String, isMetal: Bool, encodes: Bool, isSoftware: Bool = false) {
            (self.tool, self.isMetal, self.encodes, self.isSoftware) = (tool, isMetal, encodes, isSoftware)
        }
    }
    /// `protokealign`, which finds a picture's subject, faces and text.
    public var finder: String?
    /// Whether this installation has the qualified acoustic pilot.
    public var pilotAvailable = false
    public var wordSoundsAvailable = false

    public init(defaults: PyDict, face: @escaping (String) -> PyValue, clean: @escaping (PyValue) -> PyValue, motion: @escaping (String) -> Double,
                cache: String, ffmpeg: String?, rendererProblem: String? = nil) {
        (self.defaults, self.face, self.clean, self.motion) = (defaults, face, clean, motion)
        (self.cache, self.ffmpeg, self.rendererProblem) = (cache, ffmpeg, rendererProblem)
    }
}

/// The rules a look follows (`app.normalise_settings`, `app.apply_look`), the
/// same for previews, exports and saved projects.
public enum Look {
    static let director = ["director", "directorIntensity", "directorCreativity", "directorAesthetic", "directorSeed", "directorReducedMotion",
                           "directorGeneration", "directorProfile", "directorPitch", "directorArtwork", "directorReducedFlashing", "directorLocks"]
    /// Choices of an "e58" performance, and what the director calls them.
    static let performance: KeyValuePairs = ["directorLook": "look", "directorDance": "dance", "directorSubjects": "subjects", "directorBankLeft": "bankLeft", "directorBankRight": "bankRight"]
    /// How the bars of a performance stand. They are drawn differently at once, without a new plan.
    static let geometry = ["directorBarHeight", "directorBarBaseline", "directorBarReach"]
    /// What somebody makes of the effects: which of the director's are drawn and how strongly, how absurd they get, and *Motion & light* beside them.
    static let effects = ["directorMotion", "directorAbsurdity", "directorEffects", "extremeMode"]
    static let visor = ["faceVisor", "visorPerformance", "visorSeed", "visorControls"]
    /// Fixed Focus (`FixedFocus`), and the choice between it and lines.
    static let focus = ["lyricDisplay", "focusX", "focusY", "focusAlign", "focusWidth", "focusSize", "focusAhead", "focusCount", "focusFlow", "focusNextPlace",
                        "focusNextX", "focusNextY", "focusNextSize", "focusSpacing", "focusOpacity", "focusLinger"]
    static let focusRanges: [String: (Double, Double)] = ["focusX": (0.05, 0.95), "focusY": (0.05, 0.95), "focusWidth": (0.1, 0.95), "focusSize": (0.04, 0.4), "focusNextX": (-0.9, 0.9), "focusNextY": (-0.9, 0.9),
                                                          "focusNextSize": (0.2, 0.9), "focusSpacing": (0, 1.5), "focusOpacity": (0.1, 1), "focusLinger": (0, 2)]
    static let live = geometry + effects + focus + ["font", "sizeMode", "smartSize", "spacing", "lyricPosition", "lineGap", "lineCount", "accent", "active", "inactive",
                       "activeColors", "lyricPalette", "effectColors", "waveform", "motionControls", "partyEffect", "faceStyle", "faceColumns",
                       "faceColor", "faceGlow", "faceMotion", "faceBlink", "faceDials", "faceExpression", "faceSound", "faceVocals", "facePlacement",
                       "faceScale"]
    /// Settings that only reach the lyrics or the background: the face is kept when one changes.
    static let lyricsOnly = Set(focus + geometry + effects).union(["font", "sizeMode", "smartSize", "spacing", "lyricPosition", "lineGap", "lineCount", "active", "inactive",
                                          "activeColors", "lyricPalette", "effectColors", "waveform", "motionControls", "partyEffect"])
    static let motions = ["bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch"]
    static let effectLabels = ["shuffle": "Shuffle", "bounce": "Beat bounce", "pulse": "Centre pulse", "bloom": "Gradient bloom", "crest": "Outward crest",
                               "roll": "Slow roll", "wave": "Travelling wave", "stretch": "Edge stretch", "vhs": "VHS slip"]

    /// Writes the look a client has on screen into a song's settings.
    public static func apply(_ payload: PyDict, to settings: inout PyDict, defaults: PyDict) {
        let keys = (visor + live).filter(payload.contains)
        for key in keys where accepts(key, payload[key]!, defaults) { settings[key] = payload[key]! }
        if !keys.isEmpty { normalise(&settings, defaults: defaults) }
        if let intensity = payload["automationIntensity"], !intensity.isNone { settings["automationIntensity"] = bounded(intensity, 1, 0, 1.5) }
    }

    /// Only values of a setting's own type, unless it has no default.
    public static func accepts(_ key: String, _ value: PyValue, _ defaults: PyDict) -> Bool {
        if value.isNone { return true }
        guard let standard = defaults[key], !standard.isNone else { return true }
        switch (standard, value) {
        case (.bool, .bool), (.int, .int), (.int, .float), (.float, .int), (.float, .float), (.str, .str), (.list, .list), (.dict, .dict): return true
        default: return false
        }
    }

    /// `visual_automation.number`.
    static func bounded(_ value: PyValue?, _ fallback: PyValue, _ low: PyValue, _ high: PyValue) -> PyValue {
        guard let value, let number = value.number, number.isFinite else { return fallback }
        return pyMin(high, pyMax(low, value))
    }

    /// `face_performance.number`: always a fraction, and a flag is not a number.
    static func fraction(_ value: PyValue?, _ fallback: Double, _ low: Double = 0, _ high: Double = 1) -> Double {
        guard let number = value?.finite else { return fallback }
        return pyMin(high, pyMax(low, number))
    }

    public static func normalise(_ settings: inout PyDict, defaults: PyDict) {
        func choice(_ key: String, _ options: [String], _ fallback: PyValue? = nil) {
            if let text = settings[key]?.string, options.contains(text) { return }
            settings[key] = fallback ?? defaults[key] ?? PyValue.none
        }
        choice("renderer", ["automatic", "native", "compatibility"], "automatic")
        choice("automationPreset", Automation.presets, "off")
        choice("stemMode", ["automatic", "master", "supplied", "two-stem", "multi-stem"], "automatic")
        choice("acousticQuality", ["standard", "detailed"], "standard")
        settings["automationIntensity"] = bounded(settings["automationIntensity"], 1, 0, 1.5)
        settings["director"] = .bool(settings["director"] == .bool(true))
        choice("directorIntensity", ["low", "moderate", "high", "maximum"])
        choice("directorCreativity", ["low", "moderate", "high", "maximum"])
        choice("directorAesthetic", ["simple", "elegant", "lovely", "wild"])
        let seed = settings["directorSeed"]?.integer ?? 0
        settings["directorSeed"] = .int((0..<(1 << 31)).contains(seed) ? seed : 0)
        settings["directorReducedMotion"] = .bool(settings["directorReducedMotion"] == .bool(true))
        choice("directorGeneration", ["e58", "e54", "e27", "e26", "classic"])
        choice("directorLook", ["auto", "silk", "relay"], "auto")
        choice("directorDance", Choreography.Style.allCases.map(\.rawValue), "automatic")
        choice("directorSubjects", ["independent", "collective", "lighting"], "independent")
        for key in ["directorBankLeft", "directorBankRight"] where settings[key]?.string?.isEmpty != false { settings[key] = "master" }
        for (key, (standard, low, high)) in PerformanceStage.geometry { settings[key] = .float(fraction(settings[key], standard, low, high)) }
        settings["directorMotion"] = .bool(settings["directorMotion"] == .bool(true))
        settings["directorAbsurdity"] = .float(fraction(settings["directorAbsurdity"], 0))
        settings["directorEffects"] = EffectChoices.normalised(settings["directorEffects"])
        choice("directorProfile", ["precision", "gentle", "cinematic", "electronic", "party"])
        choice("directorPitch", ["off", "subtle", "expressive"])
        choice("directorArtwork", ["protect", "depth", "static"])
        choice("compositionMode", ["auto", "artwork", "protogen", "hybrid", "legacy"])
        choice("artworkFraming", ["auto", "cover", "fit"])
        choice("compositionSide", ["auto", "left", "right"])
        settings["lineCount"] = .int(Int(bounded(settings["lineCount"], 2, 1, 5).number!))
        choice("lyricDisplay", ["lines", "focus"], "lines")
        choice("focusAlign", ["left", "center", "right"], "center")
        choice("focusAhead", ["none", "segments", "words"], "words")
        choice("focusFlow", ["horizontal", "vertical"], "horizontal")
        choice("focusNextPlace", ["right", "below"], "right")
        settings["focusCount"] = .int(Int(bounded(settings["focusCount"], 3, 1, 5).number!))
        for key in focus { if let range = focusRanges[key] { settings[key] = .float(fraction(settings[key], defaults[key]?.number ?? 0, range.0, range.1)) } }
        settings["faceScale"] = .float(fraction(settings["faceScale"], 0.62, 0.15, 1.2))
        choice("facePlacement", ["upper", "center", "lower"], "upper")
        if settings["compositionFace"]?.truth == nil { settings["compositionFace"] = PyValue.none }
        settings["directorReducedFlashing"] = .bool(settings["directorReducedFlashing"] != .bool(false))
        let locks = settings["directorLocks"]?.listValue ?? []
        settings["directorLocks"] = .list(["palette", "layout", "character"].filter(locks.contains))
        choice("faceVisor", ["flat", "curved"], "flat")
        choice("visorPerformance", ["classic", "relaxed", "performer", "theatrical", "party"], "classic")
        settings["visorSeed"] = .int(Int(fraction(settings["visorSeed"], 1729, 0, 2_147_483_647)))
        settings["automationRoutes"] = settings["automationRoutes"]?.listValue.map { .list($0.prefix(48).compactMap(Automation.sanitise).map(PyValue.dict)) } ?? PyValue.none
        if settings.flag("face") || ["protogen", "hybrid"].contains(settings["compositionMode"]?.string) { settings["waveform"] = "off" }
        settings["partyEffect"] = .str(settings["partyEffect"]?.string.flatMap { effectLabels[$0] == nil ? nil : $0 } ?? "shuffle")
        if let values = settings["motionControls"]?.dictValue {
            var controls = motionControls(values)
            if settings["partyEffect"] == "shuffle", controls["enabled"]?.truthy != true { controls["frame"] = false }
            settings["motionControls"] = .dict(controls)
            let party = controls.flag("frame") || controls.flag("lights") || controls.flag("hue") || settings.flag("extremeMode")
            settings["visualMode"] = party ? "party" : "still"
        } else { settings["motionControls"] = PyValue.none }
    }

    static func motionControls(_ values: PyDict) -> PyDict {
        let standard: [String: (on: Bool, strength: Double, speed: Double)] = ["frame": (false, 0.8, 1), "lights": (true, 0.55, 0.75), "hue": (false, 0.65, 1)]
        func bounded(_ key: String, _ fallback: Double, _ low: Double, _ high: Double) -> PyValue {
            let number = values[key].map { $0.number ?? $0.string.flatMap { Double($0.stripped) } ?? fallback } ?? fallback
            return .float(number.isFinite ? pyMin(high, pyMax(low, number)) : fallback)
        }
        var controls = PyDict()
        for key in ["frame", "lights", "hue"] {
            let row = standard[key]!
            controls[key] = .bool(values[key]?.truthy ?? row.on)
            controls[key + "Strength"] = bounded(key + "Strength", row.strength, 0, 1)
            controls[key + "Speed"] = bounded(key + "Speed", row.speed, 0.25, 2)
        }
        let speed = controls["frameSpeed"]!.number!
        controls["frameSpeed"] = .float([0.5, 1, 2].min { abs($0 - speed) < abs($1 - speed) }!)
        let enabled = values["enabled"]?.listValue
        controls["enabled"] = .list((motions + ["vhs"]).map(PyValue.str).filter { enabled?.contains($0) ?? true })
        return controls
    }
}

extension PyDict {
    func number(_ key: String, _ fallback: Double) -> Double { self[key]?.number ?? fallback }
    func text(_ key: String, _ fallback: String = "") -> String { self[key]?.string ?? fallback }
    func removing(_ names: Set<String>) -> PyDict { PyDict(keys.filter { !names.contains($0) }.map { ($0, self[$0]!) }) }
}
