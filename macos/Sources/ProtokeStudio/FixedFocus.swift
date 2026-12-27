import Foundation
import ProtokeDirector
import ProtokeNumerics

/// Lyrics that take turns in one place. What is sung now stands at an anchor
/// the person chose, and the next unit replaces it there. Upcoming text has a
/// place of its own and never moves the anchor.
///
/// It draws the display units the timing already has. No time is made here.
struct FixedFocus {
    /// Settings, all as shares of the picture so that every size of video looks the same.
    struct Style: Equatable {
        enum Side: String { case left, center, right }
        enum Ahead: String { case none, segments, words }
        var x = 0.3, y = 0.74, side = Side.center
        /// The box the active text stands in. Its text never leaves it, and it is as wide for every word.
        var width = 0.44
        /// Share of the picture's shorter side.
        var size = 0.12
        var ahead = Ahead.words, count = 3, stacked = false
        /// Upcoming text has a box of its own to the right, on the same line, or stands below.
        var beside = true
        /// From there, how far the upcoming text was moved.
        var nextX = 0.0, nextY = 0.0
        /// From the anchor to text that stands below it.
        static let below = 0.115
        /// Shares of the active text's size, and of the upcoming text's own.
        var nextSize = 0.42, spacing = 0.3, opacity = 0.7
        /// Seconds the text stays, without its highlight, once the voice has stopped. It never delays the next text.
        var linger = 0.0

        init() {}
        init(_ settings: PyDict) {
            func value(_ key: String, _ fallback: Double) -> Double {
                let range = Look.focusRanges[key]!
                return Look.fraction(settings[key], fallback, range.0, range.1)
            }
            x = value("focusX", x); y = value("focusY", y); width = value("focusWidth", width); size = value("focusSize", size)
            nextX = value("focusNextX", nextX); nextY = value("focusNextY", nextY)
            nextSize = value("focusNextSize", nextSize); spacing = value("focusSpacing", spacing); opacity = value("focusOpacity", opacity); linger = value("focusLinger", linger)
            side = settings["focusAlign"]?.string.flatMap(Side.init) ?? side
            ahead = settings["focusAhead"]?.string.flatMap(Ahead.init) ?? ahead
            beside = settings["focusNextPlace"]?.string != "below"
            if !beside { nextY += Self.below }
            // Whatever the anchor, upcoming text stays in the picture.
            if !beside { nextX = min(0.97, max(0.03, x + nextX)) - x }
            nextY = min(0.97, max(0.03, y + nextY)) - y
            count = max(1, min(5, settings["focusCount"]?.integer ?? count))
            stacked = settings["focusFlow"]?.string == "vertical"
        }

        /// Where upcoming text starts, or is centred when it stands below. The words themselves have no say in it.
        func next(_ format: VideoFormat) -> Double {
            if !beside { return x + nextX }
            let part: Double = switch side { case .left: 1; case .center: 0.5; case .right: 0 }
            let gap = (0.34 + spacing) * nextSize * size * Double(min(format.width, format.height)) / Double(format.width)
            return min(0.97, max(0.03, x + part * width + gap + nextX))
        }

        /// The band of the picture the lyrics need, as shares of its height: what a face keeps clear of.
        func band(_ format: VideoFormat) -> (top: Double, bottom: Double) {
            let share = Double(min(format.width, format.height)) / Double(format.height), half = size * share * 0.55
            var top = y - half, bottom = y + half
            if ahead != .none {
                let next = nextSize * size * share, rows = stacked ? Double(count - 1) * next * (1.05 + spacing) : 0, at = y + nextY
                top = min(top, at - next * 0.55 - (nextY < 0 ? rows : 0))
                bottom = max(bottom, at + next * 0.55 + (nextY < 0 ? 0 : rows))
            }
            return (max(0, top), min(1, bottom))
        }
    }

    static func isOn(_ settings: PyDict) -> Bool { settings["lyricDisplay"]?.string == "focus" }

    /// Fixes the place, not the look. Glow and fades reach the lyrics as they do in lines. What would move
    /// them, such as the voice's pitch, brightens them instead, so the music still shows and the anchor holds.
    static func hold(_ routes: [PyValue]) -> [PyValue] {
        let moves: Set = ["x", "y", "scale", "rotation"]
        return routes.map { route in
            guard var held = route.dictValue, moves.contains(held["parameter"]?.string ?? "") else { return route }
            held["parameter"] = "glow"
            held["combine"] = "add"
            held["amount"] = .float(pyRound(pyMin(1.4, pyMax(0.35, abs(held["amount"]?.number ?? 0) * 87.5)), 4))
            return .dict(held)
        }
    }

    static func hold(_ recipe: inout PyDict) {
        recipe["layers"] = .list((recipe["layers"]?.listValue ?? []).map { layer in
            guard layer["kind"]?.string == "text", var held = layer.dictValue, let routes = held["routes"]?.listValue else { return layer }
            held["routes"] = .list(hold(routes))
            return .dict(held)
        })
    }

    /// Shorter than this is too short to read, or to see as a pause (`Presentation.policy`).
    static let least = 4.0 / 60
    /// How long before singing starts again the upcoming text appears.
    static let lead = 0.65

    /// One thing shown at the anchor.
    struct Unit: Equatable {
        /// Pieces of text. One without a time of its own is never highlighted.
        var pieces: [(text: String, timed: Bool)]
        var start, end: Double
        /// The words it belongs to.
        var words: ClosedRange<Int>
        /// Whether it begins or ends inside a word.
        var opens = true, closes = true
        var manual = false, phrase = false

        var text: String { pieces.map(\.text).joined(separator: " ") }
        var timed: Bool { pieces.contains(where: \.timed) }
        static func == (a: Unit, b: Unit) -> Bool {
            a.text == b.text && a.start == b.start && a.end == b.end && a.words == b.words && a.pieces.map(\.timed) == b.pieces.map(\.timed)
        }
    }

    // MARK: Units

    /// The timeline's display units in the order they are shown, never two at once.
    /// - fits: whether a text fits on one line at the anchor.
    static func units(_ timeline: Timeline, fits: (String) -> Bool) -> [Unit] {
        let words = timeline.words
        var found: [Unit] = []
        for line in timeline.lines ?? LyricLayout.group(words, Array(words.indices)) {
            let spoken = line.filter { words[$0].reliable }
            // A phrase sung too fast to follow word by word stays whole, as it does in lines.
            if let first = spoken.first, let last = spoken.last, spoken.allSatisfy({ words[$0]["presentation"]?.string == "phrase" }) {
                found.append(Unit(pieces: line.map { (words[$0].text, words[$0].reliable) }, start: words[first].start, end: words[last].end,
                                  words: line.first!...line.last!, phrase: true))
                continue
            }
            var place = 0
            while place < line.count {
                let index = line[place], word = words[index]
                guard word.reliable else {
                    var stop = place + 1
                    while stop < line.count, !words[line[stop]].reliable { stop += 1 }
                    let run = line[place..<stop]
                    found.append(Unit(pieces: run.map { (words[$0].text, false) }, start: word.start, end: words[run.last!].end, words: index...run.last!))
                    place = stop
                    continue
                }
                let parts = segments(word)
                if parts.isEmpty {
                    found.append(Unit(pieces: [(word.text, true)], start: word.start, end: word.end, words: index...index, manual: word.manual))
                }
                for (i, part) in parts.enumerated() {
                    found.append(Unit(pieces: [(part.text, true)], start: part.start, end: part.end, words: index...index, opens: i == 0, closes: i == parts.count - 1,
                                      manual: word.manual))
                }
                place += 1
            }
        }
        return joined(inTurn(found), fits: fits)
    }

    /// A word's parts. One that fills letter by letter is a single part here, so it does not grow at the anchor.
    static func segments(_ word: Word) -> [(text: String, start: Double, end: Double)] {
        var parts: [(prefix: String, text: String, start: Double, end: Double)] = []
        for cue in word["karaokeUnits"]?.listValue ?? [] {
            guard let prefix = cue["prefix"]?.string, let text = cue["active"]?.string, let start = cue["start"]?.number, let end = cue["end"]?.number else { return [] }
            if let last = parts.last, last.prefix == prefix { parts[parts.count - 1] = (prefix, text, last.start, end) } else { parts.append((prefix, text, start, end)) }
        }
        // In lines a very short sound is a colour that passes. Here it would be text nobody can read, so it stays with the next one.
        var shown: [(text: String, start: Double, end: Double)] = []
        for (i, part) in parts.enumerated() {
            if let last = shown.last, last.end - last.start < least - 1e-9 || (i == parts.count - 1 && part.end - part.start < least - 1e-9) {
                shown[shown.count - 1] = (last.text + part.text, last.start, part.end)
            } else { shown.append((part.text, part.start, part.end)) }
        }
        return shown.count > 1 ? shown : []
    }

    /// Units take the anchor one after another. A word without a time of its own never takes any from one that has it.
    private static func inTurn(_ units: [Unit]) -> [Unit] {
        var result: [Unit] = [], cursor = 0.0
        for (i, unit) in units.enumerated() {
            var unit = unit
            unit.start = pyMax(cursor, unit.start)
            // As in lines, a word is seen for a twentieth of a second, but not at the next one's expense.
            if unit.timed, unit.end - unit.start < 0.05 { unit.end = pyMax(unit.end, pyMin(unit.start + 0.05, i + 1 < units.count ? units[i + 1].start : .infinity)) }
            if !unit.timed, let next = units[(i + 1)...].first(where: \.timed) { unit.end = pyMin(unit.end, next.start) }
            unit.end = pyMax(unit.start, unit.end)
            cursor = unit.end
            result.append(unit)
        }
        return result
    }

    /// Shows a unit that is too short to read together with the one beside it. Both keep their times.
    private static func joined(_ units: [Unit], fits: (String) -> Bool) -> [Unit] {
        func merge(_ a: Unit, _ b: Unit) -> Unit? {
            // Without a visible time of its own, text can only be seen beside its neighbour.
            let unseen = min(a.end - a.start, b.end - b.start) < 0.01
            guard b.start - a.end < least, unseen || (!a.manual && !b.manual && !a.phrase && !b.phrase && fits(a.text + " " + b.text)) else { return nil }
            return Unit(pieces: a.pieces + b.pieces, start: a.start, end: b.end, words: a.words.lowerBound...b.words.upperBound, opens: a.opens, closes: b.closes,
                        manual: a.manual || b.manual, phrase: a.phrase || b.phrase)
        }
        var result: [Unit] = [], waiting: Unit?
        for unit in units {
            var unit = unit
            if let short = waiting {
                waiting = nil
                if let both = merge(short, unit) { unit = both }
                else if let before = result.last, let both = merge(before, short) { result[result.count - 1] = both }
                else if short.end - short.start >= 0.01 { result.append(short) }
            }
            // The parts of a word were already checked for this.
            if unit.end - unit.start < least - 1e-9, unit.opens, unit.closes, !unit.phrase { waiting = unit } else { result.append(unit) }
        }
        if let short = waiting {
            if let before = result.last, let both = merge(before, short) { result[result.count - 1] = both } else if short.end - short.start >= 0.01 { result.append(short) }
        }
        return result
    }

    // MARK: Drawing

    /// - pause: singing that starts again after this many seconds is not announced before the pause.
    static func document(_ timeline: Timeline, _ style: Style, colours: LyricSubtitles.Colours, font: String, format: VideoFormat, pause: Double) -> String {
        let width = Double(format.width), height = Double(format.height), words = timeline.words
        func room(_ x: Double) -> Double {
            let shares: Double = switch style.side { case .left: 1 - x; case .right: x; case .center: 2 * min(x, 1 - x) }
            return pyMax(0.05, shares - (style.side == .center ? 0.06 : 0.03)) * width
        }
        let box = pyMin(room(style.x), style.width * width)
        // One size for the whole song. The longest word decides whether the chosen one fits.
        let longest = words.map { LyricLayout.readingWidth($0.text) }.max() ?? 1
        let size = max(8, pyRoundInt(pyMin(style.size * Double(min(format.width, format.height)), box / pyMax(1, longest))))
        let small = max(6, pyRoundInt(Double(size) * style.nextSize)), line = box / Double(size)
        let units = units(timeline) { LyricLayout.readingWidth($0) <= line }

        let accent = LyricSubtitles.colour(colours.accent), plain = LyricSubtitles.colour(colours.active)
        var out = LyricSubtitles.heading(format, font: font, activeSize: size, inactiveSize: small, active: plain, inactive: LyricSubtitles.colour(colours.inactive))
        let anchor: String = switch style.side { case .left: "4"; case .center: "5"; case .right: "6" }
        func draw(_ layer: Int, _ kind: String, _ start: Double, _ end: Double, _ x: Double, _ y: Double, _ text: String, _ anchor: String = anchor) {
            if end - start < 0.01 { return }
            out += "Dialogue: \(layer),\(LyricSubtitles.time(start)),\(LyricSubtitles.time(end)),\(kind),,0,0,0,{\\an\(anchor)\\pos(\(pyRoundInt(x)),\(pyRoundInt(y)))}\(text)\n"
        }

        // MARK: The anchor

        // With varied colours, each line of the song is sung in one of its own.
        let varied = LyricSubtitles.varied(colours, lines: timeline.lines ?? LyricLayout.group(words, Array(words.indices)), words.count)
        let pitch = Double(size) * 1.02
        func show(_ unit: Unit, _ start: Double, _ end: Double, sung: Bool) {
            let rows = LyricFocusRows.wrap(unit.pieces, within: line)
            for (i, row) in rows.enumerated() {
                // More than one line grows away from the upcoming text, which keeps its place.
                let step = Double(i) - (style.ahead == .none ? Double(rows.count - 1) / 2 : style.nextY < 0 && !style.beside ? 0 : Double(rows.count - 1))
                let text = row.map { "{\\c\($0.timed && sung ? varied[unit.words.lowerBound] ?? accent : plain)}\(LyricSubtitles.escaped($0.text))" }.joined(separator: " ")
                draw(1, "Active", start, end, style.x * width, style.y * height + step * pitch, text)
            }
        }

        // MARK: Upcoming text

        struct Item { let text: String, inside: Bool }
        /// Upcoming text from one unit or word on, up to the next long pause.
        func items(_ first: Int, _ count: Int, gap: (Int) -> Double, _ item: (Int) -> Item) -> [Item] {
            var items: [Item] = []
            for i in first..<max(first, min(count, first + style.count)) {
                if i > first, gap(i) > pause { break }
                items.append(item(i))
            }
            return items
        }
        /// - unit: the first that is still to come.
        func upcoming(_ unit: Int, word: Int) -> [Item] {
            style.ahead == .segments
                ? items(unit, units.count, gap: { units[$0].start - units[$0 - 1].end }) { Item(text: units[$0].text, inside: !units[$0].opens && $0 > unit) }
                : items(word, words.count, gap: { words[$0].start - words[$0 - 1].end }) { Item(text: words[$0].text, inside: false) }
        }
        let nextX = style.next(format), nextY = (style.y + style.nextY) * height
        let space = (style.beside ? 0.97 - nextX : room(nextX) / width) * width / Double(small), step = Double(small) * (1.05 + style.spacing) * (style.nextY < 0 ? -1 : 1)
        let faded = String(format: "%02X", pyRoundInt(255 * (1 - style.opacity)))
        let shade = "{\\1a&H\(faded)&\\3a&H\(faded)&\\4a&H\(faded)&}"
        /// The parts of one word stand closer together than words do.
        func gap(_ inside: Bool) -> (wide: Double, text: String) {
            inside ? (0.15, "{\\fscx50} {\\fscx100}") : (0.34 + style.spacing, "{\\fsp\(pyRoundInt(style.spacing * Double(small)))} {\\fsp0}")
        }

        /// Upcoming text in its box, from its left edge on. An unseen sliver as tall as the active text gives both the same baseline.
        func follow(_ items: [Item], _ start: Double, _ end: Double) {
            let sliver = "{\\rActive\\alpha&HFF&\\fscx1}\\h{\\rInactive}" + shade
            // Between texts that run to the left, marks keep the next one nearest.
            let mark = LyricFocusRows.runsLeft(items.map(\.text)) ? "\u{200E}" : ""
            var row = "", used = 0.0
            for (i, item) in items.enumerated() {
                let text = LyricFocusRows.shortened(item.text, within: space), wide = LyricLayout.readingWidth(text), between = gap(item.inside), y = nextY + Double(i) * step
                // Text that would leave the picture is not shown.
                if style.stacked {
                    if wide > space || (i > 0 && (y < Double(small) * 0.6 || y > height - Double(small) * 0.6)) { break }
                    draw(0, "Inactive", start, end, nextX * width, y, sliver + LyricSubtitles.escaped(text), "4")
                    continue
                }
                used += (i == 0 ? 0 : between.wide) + wide
                if used > space { break }
                row += (i == 0 ? "" : mark + between.text + mark) + LyricSubtitles.escaped(text)
            }
            if !row.isEmpty { draw(0, "Inactive", start, end, nextX * width, nextY, sliver + row, "4") }
        }

        func announce(_ items: [Item], _ start: Double, _ end: Double) {
            guard style.ahead != .none, !items.isEmpty else { return }
            if style.beside { return follow(items, start, end) }
            let texts = items.map { LyricFocusRows.shortened($0.text, within: space) }
            if style.stacked {
                for (i, text) in texts.enumerated() {
                    let y = nextY + Double(i) * step
                    if i > 0, y < Double(small) * 0.6 || y > height - Double(small) * 0.6 { break }
                    draw(0, "Inactive", start, end, nextX * width, y, shade + LyricSubtitles.escaped(text))
                }
                return
            }
            var row = shade, used = 0.0
            for (i, text) in texts.enumerated() {
                let between = gap(items[i].inside), wide = LyricLayout.readingWidth(text)
                if i > 0, used + between.wide + wide > space { break }
                if i > 0 { row += between.text }
                row += LyricSubtitles.escaped(text)
                used += (i == 0 ? 0 : between.wide) + wide
            }
            draw(0, "Inactive", start, end, nextX * width, nextY, row)
        }

        /// Whether the active text runs under the upcoming text. That can only be where someone moved the two boxes into each other.
        func covers(_ unit: Unit) -> Bool {
            guard style.beside, abs(nextY - style.y * height) < Double(size) * 0.8 else { return false }
            let wide = LyricFocusRows.wrap(unit.pieces, within: line).map { LyricLayout.readingWidth($0.map(\.text).joined(separator: " ")) }.max() ?? 0
            // Reading widths leave room for wide fonts. This is closer to what is drawn.
            let share: Double = switch style.side { case .left: 1; case .center: 0.5; case .right: 0 }
            return style.x * width + share * wide * 0.78 * Double(size) > nextX * width - 0.12 * Double(small)
        }

        for (i, unit) in units.enumerated() {
            let before = i > 0 ? units[i - 1].end : -Double.infinity
            if i == 0 || unit.start - before > pause {
                // Singing starts, or starts again.
                announce(upcoming(i, word: unit.words.lowerBound), pyMax(0, pyMax(before + style.linger, unit.start - lead)), unit.start)
            }
            let next = i + 1 < units.count ? units[i + 1].start : .infinity
            if next - unit.end < least { show(unit, unit.start, next, sung: true) } else {
                show(unit, unit.start, unit.end, sung: true)
                show(unit, unit.end, pyMin(next, unit.end + style.linger), sung: false)
            }
            // Nothing moves out of the way of a very long word: what comes next waits until it has been sung.
            if next - unit.end <= pause { announce(upcoming(i + 1, word: unit.words.upperBound + 1), covers(unit) ? pyMin(next, unit.end + style.linger) : unit.start, next) }
        }
        return out
    }
}

/// Text cut into lines by its estimated width, the same on every system.
enum LyricFocusRows {
    static func wrap(_ pieces: [(text: String, timed: Bool)], within room: Double) -> [[(text: String, timed: Bool)]] {
        func width(_ row: some Sequence<(text: String, timed: Bool)>) -> Double { LyricLayout.readingWidth(row.map(\.text).joined(separator: " ")) }
        if width(pieces) <= room { return [pieces] }
        // As few lines as fit, then as even as they can be.
        func rows(_ limit: Double) -> [[(text: String, timed: Bool)]] {
            var result: [[(text: String, timed: Bool)]] = [[]]
            for piece in pieces {
                if !result[result.count - 1].isEmpty, width(result[result.count - 1] + [piece]) > limit { result.append([]) }
                result[result.count - 1].append(piece)
            }
            return result
        }
        let few = rows(room).count
        var limit = room
        while limit > 1, rows(limit * 0.95).count == few { limit *= 0.95 }
        return rows(limit)
    }

    /// Whether any of these is written from right to left.
    static func runsLeft(_ texts: [String]) -> Bool {
        texts.contains { $0.unicodeScalars.contains { (0x590...0x8FF).contains($0.value) || (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFF).contains($0.value) } }
    }

    /// A phrase that does not fit in the upcoming row is cut after a word.
    static func shortened(_ text: String, within room: Double) -> String {
        if LyricLayout.readingWidth(text) <= room { return text }
        var words = text.split(separator: " ")
        while words.count > 1, LyricLayout.readingWidth(words.joined(separator: " ") + "…") > room { words.removeLast() }
        return words.count == text.split(separator: " ").count ? text : words.joined(separator: " ") + "…"
    }
}
