import Foundation
import ProtokePerformance
import ProtokeProject

/// Written lyrics: a song's own file, or a sheet that holds a whole album
/// (`track_assets.parse_track_lyrics`, `lyrics_align.parse_lyric_sheet`).
struct LyricSheet: Equatable {
    var title: String, lines: [String]

    /// The lyrics of one song. Its first line is the title; section markers, delivery notes and style prompts are left out.
    static func track(_ path: String) throws -> LyricSheet {
        let name = (path as NSString).lastPathComponent, significant = lines(try text(path)).map(\.stripped).filter { !$0.isEmpty }
        guard let first = significant.first else { throw PreparedState.Unsupported("No lyrics found in \(name)") }
        // A plain text file may start with the first sung line.
        let titled = !path.lowercased().hasSuffix(".txt") || TrackDiscovery.canonicalStem(first) == TrackDiscovery.canonicalStem(path)
        let sung = cleaned(titled ? Array(significant.dropFirst()) : significant)
        guard !sung.isEmpty else { throw PreparedState.Unsupported("No sung lyric lines found in \(name)") }
        return LyricSheet(title: titled ? clean(first) : PythonText.splitExtension(name).stem, lines: sung)
    }

    /// The songs of a sheet, separated by lines of three or more underscores or dashes.
    static func album(_ path: String) throws -> [LyricSheet] {
        let text = try text(path), separator = try! NSRegularExpression(pattern: "^\\s*[_\\-]{3,}\\s*$", options: [.anchorsMatchLines, .useUnixLineSeparators])
        var blocks: [Substring] = [], start = text.startIndex
        for match in separator.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let range = Range(match.range, in: text)!
            blocks.append(text[start..<range.lowerBound])
            start = range.upperBound
        }
        blocks.append(text[start...])
        var sheets: [LyricSheet] = []
        for block in blocks {
            let rows = lines(String(block)).map(\.stripped).filter { !$0.isEmpty }
            guard rows.count >= 2 else { continue }
            let sheet = LyricSheet(title: rows[0], lines: Array(rows.dropFirst())), key = normalisedTitle(rows[0])
            // A repeated title keeps its first place and its last lyrics.
            if let known = sheets.firstIndex(where: { same(normalisedTitle($0.title), key) }) { sheets[known] = sheet } else { sheets.append(sheet) }
        }
        return sheets
    }

    /// The song of a sheet that an audio file is named after.
    static func match(_ sheets: [LyricSheet], audio: String) -> LyricSheet? {
        let key = normalisedTitle(PythonText.splitExtension((audio as NSString).lastPathComponent).stem)
        let titles = sheets.map { normalisedTitle($0.title) }
        if let exact = titles.firstIndex(where: { same($0, key) }) { return sheets[exact] }
        var best: (sheet: LyricSheet, ratio: Double)?
        for (sheet, title) in zip(sheets, titles) {
            let ratio = SequenceMatcher.ratio(key, title)
            if ratio > best?.ratio ?? 0 { best = (sheet, ratio) }
        }
        return best.flatMap { $0.ratio >= 0.75 ? $0.sheet : nil }
    }

    // MARK: Cleaning

    private static func expression(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: options) }
    private static let stop = expression("^\\s*(?:#{1,6}\\s*)?\\**(?:suno\\s+)?style(?:\\s+tags?)?\\**\\s*:?\\s*$|^\\s*(?:#{1,6}\\s*)?\\**(?:negative|exclude)\\s+tags?\\**\\s*:?\\s*$", .caseInsensitive)
    private static let directive = expression("^\\s*(?:#{1,6}\\s*)?\\[[^\\]]+\\](?:\\s*\\([^)]*\\))?\\s*$")
    private static let parenthetical = expression("^\\s*\\([^)]*\\)\\s*$")
    private static let metadata = expression("^\\s*\\**lyrics\\**\\s*:?\\s*$", .caseInsensitive)
    private static let bracketed = expression("\\[[^\\]]*\\]"), dashes = expression("[—–-]+")

    private static func matches(_ line: String, _ expression: NSRegularExpression) -> Bool {
        expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }
    private static func replacing(_ expression: NSRegularExpression, in line: String) -> String {
        expression.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: " ")
    }

    /// Sung lines without markup, up to the style prompt.
    static func cleaned(_ lines: [String]) -> [String] {
        var result: [String] = [], afterDirective = false
        for line in lines {
            if matches(line, stop) { break }
            if matches(line, metadata) { continue }
            if matches(line, directive) { afterDirective = true; continue }
            // Below a section marker a parenthetical is a delivery note. Elsewhere it can be a backing vocal.
            if afterDirective, matches(line, parenthetical) { continue }
            let lyric = clean(line)
            if !lyric.isEmpty { result.append(lyric); afterDirective = false }
        }
        return result
    }

    private static let punctuation = Set(".,!?;:\"“”*()[]{}#_~`".unicodeScalars)

    static func clean(_ line: String) -> String {
        var text = PythonText.nfkc(line).stripped.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
        text = replacing(bracketed, in: text).replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "/", with: " ")
        text = replacing(dashes, in: text)
        return words(String(String.UnicodeScalarView(text.unicodeScalars.filter { !punctuation.contains($0) }))).joined(separator: " ")
    }

    /// `str.split()`.
    static func words(_ text: String) -> [String] { text.unicodeScalars.split(whereSeparator: \.isPythonSpace).map { String($0) } }

    /// `str.splitlines()`.
    static func lines(_ text: String) -> [String] {
        var rows: [String] = [], current = String.UnicodeScalarView(), wasReturn = false, open = false
        for scalar in text.unicodeScalars {
            if scalar == "\n", wasReturn { wasReturn = false; continue }
            wasReturn = scalar == "\r"
            switch scalar.value {
            case 0x0A...0x0D, 0x1C...0x1E, 0x85, 0x2028, 0x2029:
                rows.append(String(current)); current = .init(); open = false
            default: current.append(scalar); open = true
            }
        }
        if open { rows.append(String(current)) }
        return rows
    }

    /// Without a track number, punctuation or case.
    static func normalisedTitle(_ title: String) -> String {
        var rest = Substring.UnicodeScalarView(PythonText.casefold(PythonText.nfkc(title)).unicodeScalars).drop(while: \.isPythonSpace)
        let digits = rest.prefix { $0.properties.numericType == .decimal }
        if !digits.isEmpty {
            // The number needs something between it and the title: a space, dot, dash or bracket.
            let after = rest.dropFirst(digits.count), spaced = after.drop(while: \.isPythonSpace)
            if let mark = spaced.first, "-._)".unicodeScalars.contains(mark) { rest = spaced.dropFirst().drop(while: \.isPythonSpace) }
            else if spaced.count < after.count { rest = spaced }
        }
        return words(String(String.UnicodeScalarView(rest.filter { PythonText.isWord($0) || $0.isPythonSpace }))).joined(separator: " ")
    }

    // MARK: Files

    private static func text(_ path: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path)), text = String(decoding: data, as: UTF8.self)
        return text.stripped.hasPrefix("{\\rtf") ? plain(richText: data) : text
    }

    private static let destinations: Set<String> = ["fonttbl", "colortbl", "stylesheet", "expandedcolortbl", "info", "themedata", "listtable", "listoverridetable", "pict", "header", "footer", "generator"]

    /// The text of a simple RTF file, as TextEdit writes it.
    static func plain(richText data: Data) -> String {
        let bytes = [UInt8](data)
        var units: [UInt16] = [], index = 0, depth = 0, skipped = 0
        // After \uN come this many plain substitutes for old readers. TextEdit writes none.
        var substitutes = 1, outer: [Int] = [], waiting = 0
        func isLetter(_ at: Int) -> Bool { at < bytes.count && (97...122).contains(bytes[at]) }
        func number(_ at: Int) -> (value: Int, end: Int)? {
            var end = at < bytes.count && bytes[at] == 45 ? at + 1 : at
            let first = end
            while end < bytes.count, (48...57).contains(bytes[end]), end - first < 9 { end += 1 }
            return end > first ? Int(String(decoding: bytes[at..<end], as: UTF8.self)).map { ($0, end) } : nil
        }
        func word(_ at: Int) -> (String, Int) {
            var end = at
            while isLetter(end) { end += 1 }
            return (String(decoding: bytes[at..<end], as: UTF8.self), end)
        }
        func add(_ text: String) { if skipped == 0 { units.append(contentsOf: text.utf16) } }
        while index < bytes.count {
            if [123, 125].contains(bytes[index]) || bytes[index] == 92 && !(index + 1 < bytes.count && bytes[index + 1] == 39) { waiting = 0 }
            switch bytes[index] {
            case 123:                                       // {
                depth += 1
                outer.append(substitutes)
                if skipped == 0, index + 1 < bytes.count, bytes[index + 1] == 92 {
                    var at = index + 2
                    if at < bytes.count, bytes[at] == 42 { at += 1 }
                    if at < bytes.count, bytes[at] == 92 { at += 1 }
                    if destinations.contains(word(at).0) { skipped = depth }
                }
                index += 1
            case 125:                                       // }
                if skipped != 0, depth == skipped { skipped = 0 }
                depth -= 1
                substitutes = outer.popLast() ?? 1
                index += 1
            case 92:                                        // a backslash
                let next = index + 1 < bytes.count ? bytes[index + 1] : 0
                if next == 39 {                             // \'xx, a Windows-1252 character
                    if waiting > 0 { waiting -= 1 }
                    else if index + 3 < bytes.count, let code = UInt8(String(decoding: bytes[index + 2...index + 3], as: UTF8.self), radix: 16) {
                        add(String(data: Data([code]), encoding: .windowsCP1252) ?? "\u{FFFD}")
                    }
                    index += 4
                } else if [92, 123, 125].contains(next) { add(String(UnicodeScalar(next))); index += 2 }
                else if next == 10 || next == 13 { add("\n"); index += 2 }
                else if next == 117, let (code, end) = number(index + 2) {      // \uN
                    if skipped == 0 { units.append(UInt16(truncatingIfNeeded: code)) }
                    waiting = substitutes
                    index = end < bytes.count && [9, 10, 11, 12, 13, 32].contains(bytes[end]) ? end + 1 : end
                } else if isLetter(index + 1) {
                    let (name, end) = word(index + 1)
                    if name == "par" || name == "line" { add("\n") } else if name == "tab" { add("\t") }
                    let value = number(end)
                    if name == "uc", let value { substitutes = max(0, value.value) }
                    index = value?.end ?? end
                    if index < bytes.count, bytes[index] == 32 { index += 1 }
                } else { index += 2 }
            case 10, 13: index += 1
            default:
                if waiting > 0 { waiting -= 1 } else { add(String(UnicodeScalar(bytes[index]))) }
                index += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}
