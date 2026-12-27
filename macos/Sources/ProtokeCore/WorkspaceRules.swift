import Foundation

/// What a settings edit in the workspace may cost. Appearance edits redraw
/// the preview; composition and direction edits regenerate the plan from the
/// saved seed; neither ever reruns recognition, separation or acoustic
/// analysis. Kept free of UI code so it can be tested and shared.
public enum WorkspaceRules {
    /// How lyrics are presented: as lines, or one unit at a time at a fixed place.
    public static let focusKeys = ["lyricDisplay", "focusX", "focusY", "focusAlign", "focusWidth", "focusSize", "focusAhead", "focusCount", "focusFlow", "focusNextPlace",
                                   "focusNextX", "focusNextY", "focusNextSize", "focusSpacing", "focusOpacity", "focusLinger"]
    /// Mirrors `LIVE_LOOK_KEYS` in app.py: redrawn without a new plan.
    public static let liveLookKeys = focusKeys + ["font", "sizeMode", "smartSize", "spacing", "lyricPosition", "lineGap", "lineCount",
                                      "accent", "active", "inactive", "activeColors", "lyricPalette", "effectColors",
                                      "waveform", "motionControls", "partyEffect", "faceStyle", "faceColumns", "faceColor",
                                      "faceGlow", "faceMotion", "faceBlink", "faceDials", "faceExpression", "faceSound",
                                      "faceVocals", "facePlacement", "faceScale"]
    /// Curved visor presentation, also live.
    public static let visorKeys = ["faceVisor", "visorPerformance", "visorSeed", "visorControls"]
    /// Settings that need a new composition layout or direction plan.
    public static let directionKeys = ["compositionMode", "artworkFraming", "compositionSide", "compositionFace",
                                       "director", "directorIntensity", "directorCreativity", "directorAesthetic",
                                       "directorReducedMotion", "directorReducedFlashing", "directorPitch", "directorArtwork",
                                       "directorProfile", "directorLocks"]
    /// The Auto Director's state, as `api/studio/director` takes and returns it.
    public static let directorKeys = ["director", "directorIntensity", "directorCreativity", "directorAesthetic",
                                      "directorReducedMotion", "directorSeed", "directorGeneration", "directorProfile",
                                      "directorPitch", "directorArtwork", "directorReducedFlashing", "directorLocks"]
    public static let compositionKeys = ["compositionMode", "artworkFraming", "compositionSide", "compositionFace",
                                         "lineCount", "facePlacement", "faceScale"]
    /// Everything one song keeps for itself.
    public static var songKeys: [String] { directorKeys + compositionKeys + visorKeys + liveLookKeys }

    /// Intensity, creativity and aesthetic of each director profile.
    public static let directorProfiles = [
        "precision": ["low", "low", "simple"], "gentle": ["low", "moderate", "lovely"], "cinematic": ["moderate", "high", "elegant"],
        "electronic": ["high", "high", "wild"], "party": ["maximum", "high", "wild"],
    ]

    /// What the inspector says about the song's arrangement while nothing else is to be said.
    public static func arrangementNote(_ settings: StudioSettings, isPrepared: Bool) -> String {
        guard isPrepared else { return "The arrangement is made when the song is prepared." }
        return settings["directorGeneration"]?.text == "e27" ? "This song keeps the arrangement it was saved with. Regenerate it for more movement and light."
            : "The arrangement stays with the song until you regenerate it."
    }

    public static func applyDirectorProfile(_ name: String, to settings: inout StudioSettings) {
        guard let axes = directorProfiles[name] else { return }
        settings["directorProfile"] = .string(name)
        settings["directorGeneration"] = .string(settings["compositionMode"]?.text == "legacy" ? "e26" : "e54")
        for (axis, value) in zip(["directorIntensity", "directorCreativity", "directorAesthetic"], axes) { settings[axis] = .string(value) }
        settings["directorPitch"] = .string(name == "precision" ? "off" : "subtle")
        settings["directorArtwork"] = .string(name == "precision" ? "static" : "depth")
    }

    /// Preparation inputs (the preparation set in tests/test_workspace_e28.py,
    /// without the export-only format, destination and renderer).
    public static let analysisKeys = ["engine", "mwCmd", "separateVocals", "separationQuality", "keepVocalStem",
                                      "stemMode", "acousticQuality", "bpm", "lyricsFile", "reuseJson", "extremeMode"]
    /// Window and inspector state. Stored per user, never in a project or a render.
    public static let interfacePreferenceKeys = ["studioInspectorTab", "timelineSpan", "appearance"]

    public enum Cost: Comparable, Sendable { case none, redraw, redirect, prepare }

    /// The most expensive work any changed key needs.
    public static func cost(from old: StudioSettings, to new: StudioSettings) -> Cost {
        var cost = Cost.none
        for key in Set(old.keys).union(new.keys) where old[key] != new[key] {
            cost = max(cost, self.cost(of: key))
        }
        return cost
    }

    public static func cost(of key: String) -> Cost {
        if analysisKeys.contains(key) { return .prepare }
        if directionKeys.contains(key) { return .redirect }
        if liveLookKeys.contains(key) || visorKeys.contains(key) { return .redraw }
        return .none
    }

    /// Applies a saved face preset exactly as stored: its dials replace the
    /// current ones whole, never merged with defaults or made symmetric.
    public static func applyFacePreset(name: String, dials: StudioSettings, to settings: inout StudioSettings) {
        settings["faceExpression"] = .string(name)
        if let motion = dials["motion"] { settings["faceMotion"] = motion }
        settings["faceDials"] = .object(dials)
    }
}

/// Runs one request at a time. Requests made while one is running collapse
/// into exactly one follow-up, which sees the latest state.
@MainActor
public final class RequestCoalescer {
    public private(set) var running = false
    private var queued = false

    public init() {}

    public func run(_ request: @MainActor () async -> Void) async {
        if running { queued = true; return }
        running = true
        defer { running = false }
        repeat {
            queued = false
            await request()
        } while queued
    }
}
