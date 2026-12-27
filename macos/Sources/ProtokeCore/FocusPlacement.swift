import Foundation

/// Placing Fixed Focus lyrics by hand in the preview. Everything is a share of
/// the picture, so a place chosen in a small window is the same place in the video.
public enum FocusPlacement {
    public enum Handle: Sendable { case active, next }
    public struct Box: Equatable, Sendable {
        public var x, y, width, height: Double
        public func contains(_ px: Double, _ py: Double) -> Bool { px >= x && px <= x + width && py >= y && py <= y + height }
    }

    public static let standard: StudioSettings = ["focusX": .number(0.3), "focusY": .number(0.74), "focusWidth": .number(0.44), "focusNextX": .number(0), "focusNextY": .number(0)]
    static let snap = 0.012
    /// From the anchor to upcoming text that stands below it.
    static let below = 0.115

    public static func isOn(_ settings: StudioSettings) -> Bool { settings["lyricDisplay"]?.text == "focus" }
    public static func showsUpcoming(_ settings: StudioSettings) -> Bool { settings["focusAhead"]?.text != "none" }

    /// Whether upcoming text has its box to the right of the active text's, on the same line. Otherwise it stands below.
    public static func isBeside(_ settings: StudioSettings) -> Bool { settings["focusNextPlace"]?.text != "below" }

    private static func value(_ settings: StudioSettings, _ key: String, _ fallback: Double) -> Double { settings[key]?.number ?? standard[key]?.number ?? fallback }

    /// Where upcoming text would stand had it not been moved: a little after the active text's box, or below the anchor.
    private static func home(_ settings: StudioSettings) -> (x: Double, y: Double) {
        let x = value(settings, "focusX", 0.3), y = value(settings, "focusY", 0.74)
        guard isBeside(settings) else { return (x, y + below) }
        let active = box(.active, settings), across = settings["format"]?.text == "portrait" ? 1 : 9.0 / 16
        return (active.x + active.width + (0.34 + value(settings, "focusSpacing", 0.3)) * value(settings, "focusNextSize", 0.42) * value(settings, "focusSize", 0.12) * across, y)
    }

    /// Where a handle's text is anchored: to the right, upcoming text starts there. The same limits as the drawn lyrics.
    public static func spot(_ handle: Handle, _ settings: StudioSettings) -> (x: Double, y: Double) {
        if handle == .active { return (value(settings, "focusX", 0.3), value(settings, "focusY", 0.74)) }
        let home = home(settings)
        return (min(0.97, max(0.03, home.x + value(settings, "focusNextX", 0))), min(0.97, max(0.03, home.y + value(settings, "focusNextY", 0))))
    }

    /// The box a handle's text stands in. Below, where upcoming text has no box, about six letters' height wide.
    public static func box(_ handle: Handle, _ settings: StudioSettings) -> Box {
        let portrait = settings["format"]?.text == "portrait", across = portrait ? 1 : 9.0 / 16, down = portrait ? 9.0 / 16 : 1
        var size = value(settings, "focusSize", 0.12), rows = 0.0, width = value(settings, "focusWidth", 0.44)
        let place = spot(handle, settings), beside = handle == .next && isBeside(settings), side = settings["focusAlign"]?.text
        if handle == .next {
            size *= value(settings, "focusNextSize", 0.42)
            if settings["focusFlow"]?.text == "vertical" { rows = (value(settings, "focusCount", 3) - 1) * size * down * (1.05 + value(settings, "focusSpacing", 0.3)) }
            width = beside ? max(0.03, 0.97 - place.x) : size * across * 6
        }
        let height = size * down * 1.25, left = beside || side == "left" ? place.x : side == "right" ? place.x - width : place.x - width / 2
        return Box(x: left, y: place.y - height / 2 - (handle == .next && place.y < value(settings, "focusY", 0.74) ? rows : 0), width: width, height: height + rows)
    }

    /// What a press at a place takes hold of.
    public static func handle(at x: Double, _ y: Double, _ settings: StudioSettings) -> Handle {
        guard showsUpcoming(settings) else { return .active }
        let next = box(.next, settings), active = box(.active, settings)
        if active.contains(x, y) { return .active }
        if next.contains(x, y) { return .next }
        func away(_ box: Box) -> Double { hypot(max(box.x - x, 0, x - box.x - box.width), max(box.y - y, 0, y - box.y - box.height)) }
        return away(next) < away(active) ? .next : .active
    }

    /// The settings after a drag that began with `settings`. The upcoming text keeps its distance when the active text moves.
    public static func moved(_ handle: Handle, from settings: StudioSettings, by dx: Double, _ dy: Double) -> StudioSettings {
        func near(_ value: Double, _ target: Double) -> Double { abs(value - target) < snap ? target : value }
        func tidy(_ value: Double) -> JSONValue { .number((value * 1000).rounded() / 1000) }
        if handle == .active {
            return ["focusX": tidy(near(min(0.95, max(0.05, value(settings, "focusX", 0.3) + dx)), 0.5)),
                    "focusY": tidy(near(min(0.95, max(0.05, value(settings, "focusY", 0.74) + dy)), 0.5))]
        }
        let home = home(settings), place = spot(.next, settings)
        return ["focusNextX": tidy(near(min(0.97, max(0.03, place.x + dx)) - home.x, 0)), "focusNextY": tidy(near(min(0.97, max(0.03, place.y + dy)) - home.y, 0))]
    }
}
