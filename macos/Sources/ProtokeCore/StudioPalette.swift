/// Colour presets and the corresponding renderer settings for both native studios.
public enum StudioPalette {
    public static let names = ["custom", "default", "christmas", "halloween", "spring", "summer", "autumn", "winter", "rave"]

    private static let colours: [String: [String]] = [
        "default": ["#FFD400", "#FFFFFF", "#8A99A8", "#A7EAFF", "#FFD1EF", "#A5F2D1"],
        "christmas": ["#FF676B", "#F4FFF5", "#9AADA2", "#A6F2B2", "#FFE1A0", "#CEF5ED"],
        "halloween": ["#FF9B3D", "#F1DCFF", "#AC94B3", "#E1B5FF", "#BDE696", "#FFB8CE"],
        "spring": ["#A5E26F", "#FFF0FA", "#A4A59F", "#FFAED7", "#CFF2FF", "#E1D3FF"],
        "summer": ["#FFDA57", "#FFF5DC", "#A1B7BB", "#A3F4ED", "#FFABC0", "#A0E3FF"],
        "autumn": ["#FF9C55", "#FFE9CC", "#B0A090", "#FFC3A0", "#F4C8DB", "#E2EBB1"],
        "winter": ["#73DCFF", "#F2FAFF", "#99ADC4", "#C0D8FF", "#E5D4FF", "#C6F4EE"],
        "rave": ["#40FFD7", "#F9F2FF", "#9F9ABD", "#FF80E6", "#E4FF79", "#A1A1FF"]
    ]

    public static func equaliserColours(_ settings: StudioSettings) -> [String] {
        let accent = settings["accent"]?.text ?? "#FFD400"
        let hues = settings["effectColors"]?.array?.compactMap(\.text)
        if let hues, hues.count >= 5 { return [accent] + Array(hues[1..<5]) }
        return [accent, "#8DCFFF", settings["active"]?.text ?? "#FFFFFF", "#C2A3EC", settings["inactive"]?.text ?? "#8A99A8"]
    }

    public static func select(_ name: String, in settings: inout StudioSettings) {
        settings["lyricPalette"] = .string(name)
        if let palette = colours[name] {
            for (key, colour) in zip(["accent", "active", "inactive"], palette) {
                settings[key] = .string(colour)
            }
        }
        updateSwatches(in: &settings)
    }

    public static func updateSwatches(in settings: inout StudioSettings, random: Bool? = nil) {
        let enabled = random ?? !(settings["activeColors"]?.array?.isEmpty ?? true)
        settings["effectColors"] = nil
        let hues = equaliserColours(settings)
        let palette = colours[settings["lyricPalette"]?.text ?? "custom"]
        settings["effectColors"] = .strings([hues[0], palette?[3] ?? hues[1], hues[2], palette?[4] ?? hues[3], hues[4]])
        let choices = [hues[2]] + Array((palette ?? colours["default"] ?? []).dropFirst(3))
        var seen = Set([hues[0], hues[4]].map { $0.uppercased() })
        settings["activeColors"] = .strings(enabled ? choices.filter { seen.insert($0.uppercased()).inserted } : [])
    }
}
