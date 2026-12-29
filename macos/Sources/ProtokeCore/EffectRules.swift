import Foundation

/// The director's effects as the inspector shows them: one switch and one strength for each, and what a change does to the settings.
public struct DirectorEffect: Sendable, Identifiable, Equatable {
    public let id, title, about, strength: String

    public static let all: [DirectorEffect] = [
        .init(id: "ribbons", title: "Ribbons", about: "One strip of light for each instrument.", strength: "Brightness"),
        .init(id: "bars", title: "Bars", about: "Two banks of frequency bands beside the character.", strength: "Brightness"),
        .init(id: "backdrop", title: "Coloured backdrop", about: "Two wide pools of colour behind the character.", strength: "Strength"),
        .init(id: "lamps", title: "Lamps and windows", about: "Light painted in the artwork shines with the voice and the chords.", strength: "Strength"),
        .init(id: "subjects", title: "Moving subjects", about: "Clear figures in the artwork breathe with the music. Lettering stays still.", strength: "Movement"),
        .init(id: "sky", title: "Fireworks and sky", about: "Light in an open night sky answers changes in the song.", strength: "Strength"),
        .init(id: "snow", title: "Snow and dust", about: "Small lights drifting in the air.", strength: "Amount"),
        .init(id: "haze", title: "Haze", about: "Air in front of the picture that catches the light.", strength: "Strength"),
        .init(id: "glow", title: "Glow", about: "Light spilling from everything bright.", strength: "Strength"),
    ]
}

extension WorkspaceRules {
    /// What the director can draw for this composition. Empty where an older arrangement or a still picture draws none of it.
    public static func directorEffects(_ settings: StudioSettings, hasArtwork: Bool) -> [DirectorEffect] {
        guard settings["director"]?.flag == true, !keepsOlderArrangement(settings), settings["compositionMode"]?.text != "legacy" else { return [] }
        let isArtwork = showsArtworkPerformance(settings, hasArtwork: hasArtwork)
        if isArtwork, settings["directorArtwork"]?.text == "static" { return [] }
        let names = isArtwork ? ["lamps", "subjects", "sky", "snow", "haze", "glow"] : ["ribbons", "bars", "backdrop", "glow"]
        return DirectorEffect.all.filter { names.contains($0.id) }
    }

    private static func row(_ effect: String, _ settings: StudioSettings) -> StudioSettings { settings["directorEffects"]?.fields?[effect]?.fields ?? [:] }
    private static func change(_ effect: String, _ key: String, _ value: JSONValue, _ settings: inout StudioSettings) {
        var all = settings["directorEffects"]?.fields ?? [:], own = row(effect, settings)
        own[key] = value
        all[effect] = .object(own)
        settings["directorEffects"] = .object(all)
    }

    public static func isOn(_ effect: String, _ settings: StudioSettings) -> Bool {
        let look = settings["directorLook"]?.text ?? "auto", isShown = row(effect, settings)["on"]?.flag ?? true
        switch effect {
        case "ribbons": return look != "relay" && isShown
        case "bars": return look != "silk" && isShown
        case "subjects": return settings["directorArtwork"]?.text == "depth" && isShown
        default: return isShown
        }
    }

    /// Ribbons and bars share the stage: with one of them off, the director arranges the song for the other alone.
    public static func turn(_ effect: String, on: Bool, in settings: inout StudioSettings) {
        let pair = ["ribbons": ("bars", "relay"), "bars": ("ribbons", "silk")]
        if let (other, alone) = pair[effect] {
            let hasOther = isOn(other, settings)
            for (name, isOn) in [(effect, on), (other, hasOther)] { change(name, "on", .bool(isOn), &settings) }
            settings["directorLook"] = .string(on && hasOther ? "auto" : on ? (effect == "ribbons" ? "silk" : "relay") : hasOther ? alone : "auto")
            return
        }
        change(effect, "on", .bool(on), &settings)
        if effect == "subjects" { settings["directorArtwork"] = .string(on ? "depth" : "protect") }
    }

    public static func amount(of effect: String, _ settings: StudioSettings) -> Double { row(effect, settings)["amount"]?.number ?? 1 }
    public static func setAmount(_ value: Double, of effect: String, in settings: inout StudioSettings) { change(effect, "amount", .number(value), &settings) }

    /// Whether *Motion & light* draws. Under the director it is a choice of its own, so songs keep the picture they were saved with.
    public static func showsMotion(_ settings: StudioSettings) -> Bool { settings["director"]?.flag != true || settings["directorMotion"]?.flag == true }

    /// Songs saved with one of the retired musical presets keep it until somebody removes it. The director replaces it.
    public static func hasOlderAutomation(_ settings: StudioSettings) -> Bool {
        settings["automationPreset"]?.text ?? "off" != "off" || settings["automationRoutes"]?.array?.isEmpty == false
    }
    /// A video that follows the music makes sense without lyrics.
    public static func canSkipLyrics(_ settings: StudioSettings) -> Bool {
        settings["director"]?.flag == true || settings["visualMode"]?.text == "party"
    }
    /// A saved look without the retired preset, which nothing in the window could change any more.
    public static func withoutAutomation(_ look: StudioSettings) -> StudioSettings { look.filter { !$0.key.hasPrefix("automation") } }

    public static func isStrobing(_ settings: StudioSettings) -> Bool { settings["extremeMode"]?.flag == true && showsMotion(settings) }
    /// The strobe belongs to *Motion & light* and brings it along.
    public static func strobe(_ on: Bool, in settings: inout StudioSettings, motion: StudioSettings) {
        settings["extremeMode"] = .bool(on)
        guard on else { return }
        if settings["director"]?.flag == true { settings["directorMotion"] = .bool(true) }
        if settings["motionControls"]?.fields == nil { settings["motionControls"] = .object(motion) }
    }
}
