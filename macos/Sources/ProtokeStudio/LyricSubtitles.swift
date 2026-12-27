import Foundation
import ProtokeDirector
import ProtokeNumerics

/// Karaoke subtitles in ASS (`lyrics_engine.build_ass`), read by libass in both renderers.
///
/// Several lines stay on screen as a stable page. Only the colour emphasis
/// moves as the song advances.
struct LyricSubtitles {
    struct Colours {
        var accent = "#FFD400", active = "#FFFFFF", inactive = "#8A99A8"
        /// Colours a line may take, when lines vary.
        var choices: [PyValue]?
        var seed: UInt64 = 0
    }

    static let header = """
    [Script Info]
    Title: Lyric video subtitles
    ScriptType: v4.00+
    PlayResX: %WIDTH%
    PlayResY: %HEIGHT%
    WrapStyle: 2
    ScaledBorderAndShadow: yes

    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Active,%FONT%,%ASIZE%,%ACTIVE%,%ACTIVE%,&H000000&,&H80000000,-1,0,0,0,100,100,0,0,1,%AOUT%,2,5,60,60,0,1
    Style: Inactive,%FONT%,%ISIZE%,%INACTIVE%,%INACTIVE%,&H000000&,&H80000000,-1,0,0,0,100,100,0,0,1,%IOUT%,2,5,60,60,0,1

    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Text

    """

    static func time(_ seconds: Double) -> String {
        let total = pyRoundInt(pyMax(0, seconds) * 100)
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(total / 360_000):\(two(total % 360_000 / 6000)):\(two(total % 6000 / 100)).\(two(total % 100))"
    }

    /// `#RRGGBB` as ASS spells it.
    static func colour(_ hex: String) -> String {
        let h = Array(hex.drop { $0 == "#" })
        func part(_ range: Range<Int>) -> String { String(h[min(range.lowerBound, h.count)..<min(range.upperBound, h.count)]).uppercased() }
        return "&H\(part(4..<6))\(part(2..<4))\(part(0..<2))&"
    }

    static func escaped(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { out.append(scalar == "{" ? "(" : scalar == "}" ? ")" : scalar == "\\" ? "/" : scalar) }
        return String(out)
    }

    static func isColour(_ value: PyValue) -> Bool {
        guard let text = value.string, text.utf8.count == 7, text.hasPrefix("#") else { return false }
        return text.utf8.dropFirst().allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    static func heading(_ format: VideoFormat, font: String, activeSize: Int, inactiveSize: Int, active: String, inactive: String) -> String {
        var out = header
        for (key, value) in [("WIDTH", "\(format.width)"), ("HEIGHT", "\(format.height)"), ("FONT", font), ("ASIZE", "\(activeSize)"), ("ISIZE", "\(inactiveSize)"),
                             ("ACTIVE", active), ("INACTIVE", inactive), ("AOUT", "\(max(3, pyRoundInt(Double(activeSize) / 17)))"),
                             ("IOUT", "\(max(2, pyRoundInt(Double(inactiveSize) / 17)))")] {
            out = out.replacingOccurrences(of: "%\(key)%", with: value)
        }
        return out
    }

    /// The colours that may take turns, without the highlight's and the inactive one.
    static func choices(_ colours: Colours) -> [String] {
        var choices: [String] = []
        for value in (colours.choices ?? []).prefix(12) where isColour(value) {
            let ass = colour(value.string!)
            if !choices.contains(ass) { choices.append(ass) }
        }
        return choices.filter { $0 != colour(colours.accent) && $0 != colour(colours.inactive) }
    }

    /// One colour for each line's words, never the same twice in a row. Nothing when colours do not vary.
    static func varied(_ colours: Colours, lines: [[Int]], _ count: Int) -> [String?] {
        var result = [String?](repeating: nil, count: count), previous: String?, random = PythonRandom(seed: colours.seed)
        let choices = choices(colours)
        guard !choices.isEmpty else { return result }
        for line in lines {
            let eligible = choices.filter { $0 != previous }, pool = eligible.isEmpty ? choices : eligible
            previous = pool[random.randrange(pool.count)]
            for word in line { result[word] = previous }
        }
        return result
    }

    private struct Line { let words: [Word]; var start: Double { words.first!.start }; var end: Double { words.last!.end } }

    static func document(_ words: [Word], _ layout: LyricLayout, colours: Colours, font: String, format: VideoFormat, inactiveY: Int,
                         linesPerPage: Int, position: String, region: Region?, hold: Double = 0.35, lead: Double = 0.65) -> String {
        let perPage = max(1, min(linesPerPage, 5)), gap = layout.gap
        let accent = colour(colours.accent), active = colour(colours.active), inactive = colour(colours.inactive)
        let choices = choices(colours)

        var out = heading(format, font: font, activeSize: layout.activeSize, inactiveSize: layout.inactiveSize, active: active, inactive: inactive)
        let height = Double(format.height)
        let centre = region.map { pyRoundInt(($0.x + $0.width / 2) * Double(format.width)) } ?? format.width / 2
        let lines = layout.lines.map { Line(words: $0.map { words[$0] }) }
        let pages = stride(from: 0, to: lines.count, by: perPage).map { Array(lines[$0..<min($0 + perPage, lines.count)]) }
        var previous: String?, random = PythonRandom(seed: colours.seed)
        for (number, page) in pages.enumerated() {
            let lineColours = page.map { _ -> String in
                let eligible = choices.filter { $0 != previous }, pool = eligible.isEmpty ? choices : eligible
                previous = choices.isEmpty ? active : pool[random.randrange(pool.count)]
                return previous!
            }
            let from = pyMax(number > 0 ? pages[number - 1].last!.end : 0, page[0].start - lead)
            let until = number + 1 < pages.count ? pyMax(page.last!.end, pages[number + 1][0].start - lead) : page.last!.end + hold

            let spread = Double(gap * (page.count - 1)) / 2
            let firstY = region.map { pyRoundInt(($0.y + $0.height / 2) * height - spread) }
                ?? (position == "center" ? pyRoundInt(height / 2 - spread) : inactiveY - gap * (page.count - 1))
            let plain = page.map { $0.words.map { escaped($0.text) } }

            func draw(_ start: Double, _ end: Double, _ current: Int, _ highlight: (line: Int, word: Int?)? = nil, _ cue: PyValue? = nil) {
                if end - start < 0.01 { return }
                let times = "\(time(start)),\(time(end))"
                for (index, line) in page.enumerated() {
                    let isCurrent = index == current, base = isCurrent ? lineColours[index] : inactive
                    var text = isCurrent && !choices.isEmpty ? "{\\c\(base)}" : ""
                    for (place, word) in line.words.enumerated() {
                        if place > 0 { text += " " }
                        if let highlight, highlight.line == index, highlight.word.map({ $0 == place }) ?? word.reliable {
                            if let cue {
                                text += "\(escaped(cue["prefix"]!.string!)){\\c\(accent)}\(escaped(cue["active"]!.string!)){\\c\(base)}\(escaped(cue["suffix"]!.string!))"
                            } else {
                                text += "{\\c\(accent)}\(plain[index][place]){\\c\(base)}"
                            }
                        } else { text += plain[index][place] }
                    }
                    out += "Dialogue: 0,\(times),\(isCurrent ? "Active" : "Inactive"),,0,0,0,{\\an5\\pos(\(centre),\(firstY + index * gap))}\(text)\n"
                }
            }

            var cursor = from, current = 0
            for (index, line) in page.enumerated() {
                let spoken = line.words.filter(\.reliable)
                if !spoken.isEmpty, spoken.allSatisfy({ $0["presentation"]?.string == "phrase" }) {
                    let start = spoken.first!.start, end = spoken.last!.end
                    if start > cursor { draw(cursor, start, current) }
                    draw(pyMax(start, cursor), end, index, (index, nil))
                    current = index
                    cursor = pyMax(cursor, end)
                    continue
                }
                var place = 0
                while place < line.words.count {
                    let word = line.words[place], timed = word.reliable
                    var stop = place + 1
                    // Words without a time of their own share one stretch.
                    if !timed { while stop < line.words.count, !line.words[stop].reliable { stop += 1 } }
                    let start = word.start, end = timed ? pyMax(line.words[stop - 1].end, start + 0.05) : line.words[stop - 1].end
                    if start > cursor { draw(cursor, start, current) }
                    let cues = timed ? word["karaokeUnits"]?.listValue ?? [] : []
                    if cues.isEmpty {
                        draw(pyMax(start, cursor), end, index, timed ? (index, place) : nil)
                    } else {
                        cursor = pyMax(start, cursor)
                        for cue in cues {
                            let low = pyMax(cursor, cue["start"]!.number!), high = pyMin(end, cue["end"]!.number!)
                            if high <= low { continue }
                            if low > cursor { draw(cursor, low, index) }
                            draw(low, high, index, (index, place), cue)
                            cursor = high
                        }
                        if end > cursor { draw(cursor, end, index) }
                    }
                    current = index
                    cursor = pyMax(cursor, end)
                    place = stop
                }
            }
            if until > cursor { draw(cursor, until, current) }
        }
        return out
    }
}

extension PreparedState {
    /// The lyric track for a timeline. A scene plan decides the colours and the
    /// place; everything else stays the person's.
    func lyrics(_ timeline: Timeline, plan: PyValue?) throws -> String {
        let format = try VideoFormat.named(settings["format"]?.string ?? "")
        func colour(_ key: String) -> String? { (plan?["typography"]?.ifTruthy ?? .dict(settings))[key]?.string }
        var colours = LyricSubtitles.Colours(accent: colour("accent") ?? "#FFD400", active: colour("active") ?? "#FFFFFF", inactive: colour("inactive") ?? "#8A99A8",
                                             choices: settings["activeColors"]?.listValue, seed: colourSeed)
        if plan?["typography"]?.truthy == true { colours.choices = nil }
        if FixedFocus.isOn(settings) {
            return FixedFocus.document(timeline, .init(settings), colours: colours, font: settings["font"]?.string ?? "", format: format, pause: settings["lineGap"]?.number ?? 1.2)
        }
        let layoutPlan = plan?["layout"]?.ifTruthy, region = Region(layoutPlan?["lyrics"])
        let karaoke = layoutPlan?["composition"]?.truthy == true
        let smart = layoutPlan != nil && !karaoke || settings["smartSize"]?.truthy == true
        let layout = LyricLayout.make(timeline, sizeMode: settings["sizeMode"]?.string ?? "default", spacing: settings["spacing"]?.string ?? "tight", smart: smart,
                                      gapBreak: settings["lineGap"]?.number ?? 1.2, format: format, region: region, karaoke: karaoke)
        var perPage = settings["lineCount"]?.integer ?? 2
        if let region, !karaoke {
            perPage = max(1, min(perPage, 3, Int(((region.height * Double(format.height) - Double(layout.activeSize)) / Double(max(1, layout.gap))).rounded(.down)) + 1))
        }
        let waveform = settings["waveform"]?.string ?? "off"
        return LyricSubtitles.document(timeline.words, layout, colours: colours, font: settings["font"]?.string ?? "", format: format,
                                       inactiveY: LyricLayout.baseline(format, activeSize: layout.activeSize, waveform: waveform), linesPerPage: perPage,
                                       position: settings["lyricPosition"]?.string ?? "lower", region: region)
    }
}
