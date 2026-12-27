import Foundation
import ProtokeDirector
import ProtokePerformance
import ProtokeProject

/// Supplied lyrics own the text, the recording owns the time.
///
/// The performed timeline mixes written words that were found with whatever the
/// recogniser heard in between. Here every written word gets its place back, in
/// the lyrics' order, lines and spelling. Heard words lend their time and are
/// never shown in place of a written one. What stays open is marked, not guessed:
/// a word heard differently is `provisional` and says what was `heard`; a word
/// nobody can place has `timing_reliable` false, so it is read but not highlighted.
enum WrittenWords {
    static let version = 1

    struct Result {
        var lines: [[Word]]
        /// Where each word of the timeline went. Words that are not shown are missing.
        var places: [Int: Int]
        /// Heard, and not in the lyrics.
        var unwritten: [Word]
        /// Written lines the recording has no room for.
        var omitted: [String]
        var summary: PyDict
    }

    private struct Token { let text: String, key: String, line: Int, offset: Int }

    /// - timeline: the performed words in order.
    /// - written: the cleaned lines of the lyrics.
    /// - events: what the phoneme pass matched in the recording.
    /// - rate: the clock of those events.
    /// - edited: words of the timeline that were timed by hand. They are always shown.
    /// - observed: the recogniser's own words, which may hold more than the timeline kept of them.
    static func restore(_ timeline: [Word], written: [String], events: [PyValue] = [], rate: Double = 16_000, edited: Set<Int> = [], observed: [Word] = []) -> Result {
        var tokens: [Token] = [], offset = 0
        for (row, line) in written.enumerated() {
            var at = offset
            for text in LyricSheet.words(line) { tokens.append(Token(text: text, key: key(text), line: row, offset: at)); at += text.utf16.count + 1 }
            offset += line.utf16.count + 1
        }
        guard !tokens.isEmpty else { return Result(lines: [timeline], places: Dictionary(uniqueKeysWithValues: timeline.indices.map { ($0, $0) }), unwritten: [], omitted: [], summary: PyDict()) }
        let timeline = whole(timeline, observed, tokens, edited)
        let heard = timeline.map { key($0.text) }, known = timeline.map { word in named(word, tokens) }
        let isExtra = timeline.map { ["added", "repeated"].contains($0["kind"]?.string ?? "") }

        // 1. Words that are the same in both, in order.
        var source = [Range<Int>?](repeating: nil, count: tokens.count), group = [Range<Int>?](repeating: nil, count: tokens.count)
        // Read backwards, so that a phrase sung twice is first found where it is sung first.
        let ends = (heard.count - 1, tokens.count - 1)
        for (t, w) in anchors(heard.reversed(), known.reversed().map { $0.map { ends.1 - $0 } }, isExtra.reversed(), tokens.reversed()) {
            source[ends.1 - w] = ends.0 - t..<ends.0 - t + 1
            group[ends.1 - w] = ends.1 - w..<ends.1 - w + 1
        }

        // 2. In every hole, the heard words that stand for written ones.
        var from = 0, last = -1
        while from < tokens.count {
            if let found = source[from] { last = found.upperBound - 1; from += 1; continue }
            var to = from
            while to < tokens.count, source[to] == nil { to += 1 }
            let next = to < tokens.count ? source[to]!.lowerBound : timeline.count
            for (w, t) in pairs(from..<to, last + 1..<next, tokens, heard) { for index in w { source[index] = t; group[index] = w } }
            from = to
        }

        // 3. Times.
        var spans: [Int: (Double, Double)] = [:]
        for event in events where event["kind"]?.string == "matched" {
            guard let ids = event["sourceWordIDs"]?.listValue, ids.count == 1, let index = index(ids[0].string, tokens),
                  let a = event["span"]?["start"]?.number, let b = event["span"]?["end"]?.number, b > a, rate > 0 else { continue }
            spans[index] = (a / rate, b / rate)
        }
        var words = [Word?](repeating: nil, count: tokens.count), places: [Int: Int] = [:], changed = 0
        for index in tokens.indices {
            guard let t = source[index], let w = group[index] else { continue }
            let token = tokens[index]
            if w.count == 1, t.count == 1 {
                let old = timeline[t.lowerBound]
                var word = old
                word["text"] = .str(token.text)
                if !same(old.text, token.text) { for key in ["supportedSyllables", "acousticPhones", "supportedGroups"] { word[key] = nil } }
                if heard[t.lowerBound] != token.key { word = marked(word, heard: old.text); changed += 1 }
                words[index] = word
                places[t.lowerBound] = index
                continue
            }
            // Several words share one stretch of sound. Its edges are measured, what lies between is estimated.
            let start = timeline[t.lowerBound].start, end = max(start, t.map { timeline[$0].end }.max()!)
            let own = w.compactMap { spans[$0] }
            var edges = (start, end)
            if w.count > 1 {
                if own.count == w.count, zip(own, own.dropFirst()).allSatisfy({ $0.0 < $1.0 }), own.allSatisfy({ $0.0 >= start - 0.1 && $0.1 <= end + 0.1 }) { edges = spans[index]! }
                else {
                    let sizes = w.map { Double(max(1, tokens[$0].key.count)) }, total = sizes.reduce(0, +), before = sizes[..<(index - w.lowerBound)].reduce(0, +)
                    edges = (start + (end - start) * before / total, start + (end - start) * (before + sizes[index - w.lowerBound]) / total)
                }
            }
            let said = t.map { timeline[$0].text }.joined(separator: " ")
            words[index] = marked(fresh(token.text, edges.0, edges.1, "written:\(index)"), heard: said)
            changed += 1
            if index == w.lowerBound { places[t.lowerBound] = index }
        }
        // A word the phoneme pass found where nothing else is sung.
        for index in tokens.indices where words[index] == nil {
            guard let (start, end) = spans[index], end - start >= 0.04 else { continue }
            let before = words[..<index].last { $0 != nil }??.end ?? 0, after = words[(index + 1)...].first { $0 != nil }??.start ?? .infinity
            if start >= before - 0.03, end <= after + 0.03 { words[index] = marked(fresh(tokens[index].text, max(start, before), min(end, after), "written:\(index)"), heard: nil) }
        }

        // 4. A line without a single found word and without room was not sung.
        var omitted: [String] = [], isLeftOut = Set<Int>()
        let rows = Dictionary(grouping: tokens.indices, by: { tokens[$0].line })
        for (row, line) in rows.sorted(by: { $0.key < $1.key }) where line.allSatisfy({ words[$0] == nil }) {
            let before = words[..<line[0]].last { $0 != nil }??.end ?? 0, after = words[(line.last! + 1)...].first { $0 != nil }??.start
            if let after, after - before < max(0.3, 0.12 * Double(line.count)) { omitted.append(written[row]); isLeftOut.formUnion(line) }
        }
        // The other words nobody can place are read between their neighbours. These bounds are not times they are sung at.
        var at = 0, untimed = 0
        while at < tokens.count {
            if words[at] != nil || isLeftOut.contains(at) { at += 1; continue }
            var to = at
            while to < tokens.count, words[to] == nil, !isLeftOut.contains(to) { to += 1 }
            let span = 0.45 * Double(to - at), before = words[..<at].last { $0 != nil }??.end, after = words[to...].first { $0 != nil }??.start
            let start = before ?? after.map { max(0, $0 - span) } ?? 0, end = max(start, after ?? start + span), step = (end - start) / Double(to - at)
            for index in at..<to {
                words[index] = fresh(tokens[index].text, start + Double(index - at) * step, start + Double(index - at + 1) * step, "written:\(index)")
                    .with(("timing_reliable", false), ("timingStatus", "unresolved"))
            }
            untimed += to - at
            at = to
        }

        // 5. What was heard beside the lyrics. Lines sung again are kept, the rest is only reported.
        let used = Set(source.compactMap { $0 }.flatMap { Array($0) })
        var inserted: [(after: Int, words: [(Int, Word)])] = [], unwritten: [Word] = []
        var t = 0
        while t < timeline.count {
            if used.contains(t) { t += 1; continue }
            var to = t
            while to < timeline.count, !used.contains(to), to == t || timeline[to].start - timeline[to - 1].end < 1 { to += 1 }
            let after = tokens.indices.last { source[$0].map { $0.lowerBound < t } ?? false } ?? -1
            let near = max(0, after - 24)..<min(tokens.count, after + 24)
            var index = t
            while index < to {
                var length = to - index, spelling: [String]?
                while length >= 1 {
                    let run = Array(heard[index..<index + length])
                    if length > 1 || timeline[index]["kind"]?.string == "repeated", !run.contains(""),
                       let first = near.first(where: { $0 + length <= near.upperBound && zip(run, $0..<$0 + length).allSatisfy { $0 == tokens[$1].key } }) {
                        spelling = (first..<first + length).map { tokens[$0].text }
                        break
                    }
                    length -= 1
                }
                if let spelling {
                    inserted.append((after, spelling.enumerated().map { offset, text in
                        let old = timeline[index + offset]
                        return (index + offset, (same(old.text, text) ? old : old.with(("text", .str(text)), ("supportedSyllables", []), ("acousticPhones", []))).with(("kind", "repeated")))
                    }))
                    index += length
                } else {
                    if edited.contains(index) { inserted.append((after, [(index, timeline[index])])) } else { unwritten.append(timeline[index]) }
                    index += 1
                }
            }
            t = to
        }

        // 6. The lyrics' own lines.
        var lines: [[Word]] = [], order: [Int: Int] = [:], count = 0
        var waiting = inserted[...]
        func place(_ rows: [(Int, Word)]) { for (old, _) in rows { order[old] = count; count += 1 } }
        while let first = waiting.first, first.after < 0 { lines.append(first.words.map(\.1)); place(first.words); waiting.removeFirst() }
        for (_, line) in rows.sorted(by: { $0.key < $1.key }) {
            var row: [Word] = [], extra: [[(Int, Word)]] = []
            for index in line {
                if let word = words[index], !isLeftOut.contains(index) {
                    row.append(word)
                    for (old, new) in places where new == index { order[old] = count }
                    count += 1
                }
                while let first = waiting.first, first.after == index {
                    if index == line.last { extra.append(first.words) } else { row += first.words.map(\.1); place(first.words) }
                    waiting.removeFirst()
                }
            }
            if !row.isEmpty { lines.append(row) }
            for more in extra { lines.append(more.map(\.1)); place(more) }
        }
        let found = tokens.count - untimed - isLeftOut.count
        return Result(lines: lines, places: order, unwritten: unwritten, omitted: omitted, summary: PyDict([
            ("written", .int(tokens.count)), ("placed", .int(found)), ("heardDifferently", .int(changed)), ("untimed", .int(untimed)),
            ("omitted", .list(omitted.map(PyValue.str))), ("unwritten", .list(unwritten.map { .dict(PyDict([("text", .str($0.text)), ("start", .float($0.start)), ("end", .float($0.end))])) })),
        ]))
    }

    /// Whether the lyrics could be those of another recording.
    static func isDoubtful(_ summary: PyValue?) -> Bool {
        guard let written = summary?["written"]?.number, let placed = summary?["placed"]?.number, written >= 12 else { return false }
        return placed < written * 0.35
    }

    // MARK: Parts

    /// The recogniser writes "year.32!" as one word, and the timeline keeps only "year" of it with all of its time.
    /// Such a word gets its whole text back when the lyrics go on with the rest of it.
    private static func whole(_ timeline: [Word], _ observed: [Word], _ tokens: [Token], _ edited: Set<Int>) -> [Word] {
        var result = timeline
        for all in observed {
            let full = key(all.text)
            guard let index = timeline.firstIndex(where: { abs($0.start - all.start) < 0.06 && abs($0.end - all.end) < 0.06 }), !edited.contains(index) else { continue }
            let part = key(timeline[index].text), isFirst = full.hasPrefix(part)
            guard !part.isEmpty, full.count >= part.count + 3, isFirst || full.hasSuffix(part) else { continue }
            // Another word may already have been given the rest.
            let shares = timeline.indices.contains { $0 != index && timeline[$0].reliable && min(timeline[$0].end, all.end) - max(timeline[$0].start, all.start) > 0.04 }
            let rest = isFirst ? String(full.dropFirst(part.count)) : String(full.dropLast(part.count))
            let isWritten = tokens.indices.contains { at in
                tokens[at].key == part && (1...4).contains { count in
                    let run = isFirst ? at + 1..<at + 1 + count : at - count..<at
                    guard run.lowerBound >= 0, run.upperBound <= tokens.count else { return false }
                    return SequenceMatcher.ratio(rest, tokens[run].map(\.key).joined()) >= 0.75
                }
            }
            guard !shares, isWritten else { continue }
            result[index]["text"] = .str(all.text)
            result[index]["sourceWordIDs"] = nil
        }
        return result
    }

    private static func fresh(_ text: String, _ start: Double, _ end: Double, _ id: String) -> Word {
        PyDict([("text", .str(text)), ("start", .float(start)), ("end", .float(end)), ("occurrenceID", .str(id)), ("kind", "matched"), ("timingStatus", "provisional")])
    }

    private static func marked(_ word: Word, heard: String?) -> Word {
        let word = word.with(("kind", "matched"), ("timingStatus", "provisional"))
        return heard.map { word.with(("heard", .str($0))) } ?? word
    }

    /// Letters and digits without case. Numbers are compared as they are said in English.
    static func key(_ text: String) -> String {
        var result = "", digits = ""
        func close() { if !digits.isEmpty { result += Int(digits).flatMap(spoken) ?? digits; digits = "" } }
        for scalar in PythonText.casefold(PythonText.nfkc(text)).unicodeScalars where scalar != "_" && PythonText.isWord(scalar) {
            if (48...57).contains(scalar.value) { digits.unicodeScalars.append(scalar) } else { close(); result.unicodeScalars.append(scalar) }
        }
        close()
        return result
    }

    private static func spoken(_ number: Int) -> String? {
        let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                     "seventeen", "eighteen", "nineteen"], tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        switch number {
        case 0..<20: return small[number]
        case 20..<100: return tens[number / 10] + (number % 10 == 0 ? "" : small[number % 10])
        default: return nil
        }
    }

    private static func index(_ id: String?, _ tokens: [Token]) -> Int? {
        guard let start = id?.split(separator: ":").first.flatMap({ Int($0) }) else { return nil }
        var low = 0, high = tokens.count
        while low < high { let middle = (low + high) / 2; if tokens[middle].offset <= start { low = middle + 1 } else { high = middle } }
        return low > 0 && start < tokens[low - 1].offset + tokens[low - 1].text.utf16.count ? low - 1 : nil
    }

    /// The written word the phoneme pass says this is, when its text agrees.
    private static func named(_ word: Word, _ tokens: [Token]) -> Int? {
        guard word["kind"]?.string == "matched", let ids = word["sourceWordIDs"]?.listValue, ids.count == 1, let index = index(ids[0].string, tokens) else { return nil }
        return tokens[index].key == key(word.text) ? index : nil
    }

    private static func anchors(_ heard: [String], _ known: [Int?], _ isExtra: [Bool], _ tokens: [Token]) -> [(Int, Int)] {
        let gap = -0.45, width = tokens.count + 1
        var known2: [String: [String: Double]] = [:]
        func ratio(_ a: String, _ b: String) -> Double {
            if a == b { return a.isEmpty ? 0 : 1 }
            if let value = known2[a]?[b] { return value }
            let value = a.isEmpty || b.isEmpty ? 0 : SequenceMatcher.ratio(a, b)
            known2[a, default: [:]][b] = value
            return value
        }
        // Two tables: ways that end in a pair, and ways that end in a word left out. Pairs that
        // follow each other are worth more, so a repeated phrase is not made up of parts of both.
        let together = 0.3, count = (heard.count + 1) * width
        var paired = [Double](repeating: -.infinity, count: width), left = (0...tokens.count).map { Double($0) * gap }
        var fromPair = [Bool](repeating: false, count: count), step = [UInt8](repeating: 1, count: count), gapFromPair = fromPair
        paired[0] = 0
        for i in heard.indices {
            var pairedNow = [Double](repeating: -.infinity, count: width), leftNow = pairedNow
            leftNow[0] = Double(i + 1) * gap
            step[(i + 1) * width] = 0
            for j in 1...tokens.count {
                let at = (i + 1) * width + j
                if !isExtra[i], known[i] == nil || known[i] == j - 1 {
                    let value = known[i] == j - 1 ? 4 : ratio(heard[i], tokens[j - 1].key) * 2 - 1
                    fromPair[at] = paired[j - 1] + together >= left[j - 1]
                    pairedNow[j] = max(paired[j - 1] + together, left[j - 1]) + value
                }
                let up = max(paired[j], left[j]) + gap, back = max(pairedNow[j - 1], leftNow[j - 1]) + gap
                leftNow[j] = max(up, back)
                step[at] = up >= back ? 0 : 1
                gapFromPair[at] = up >= back ? paired[j] >= left[j] : pairedNow[j - 1] >= leftNow[j - 1]
            }
            (paired, left) = (pairedNow, leftNow)
        }
        var found: [(Int, Int)] = [], i = heard.count, j = tokens.count, isPair = paired[j] >= left[j]
        while i > 0, j > 0 {
            let at = i * width + j
            if isPair {
                if known[i - 1] == j - 1 || ratio(heard[i - 1], tokens[j - 1].key) == 1 { found.append((i - 1, j - 1)) }
                isPair = fromPair[at]; i -= 1; j -= 1
            } else {
                isPair = gapFromPair[at]
                if step[at] == 0 { i -= 1 } else { j -= 1 }
            }
        }
        return found.reversed()
    }

    /// The best way for the heard words of one hole to stand for its written ones: one for one, one for a few, or a few for one.
    private static func pairs(_ w: Range<Int>, _ t: Range<Int>, _ tokens: [Token], _ heard: [String]) -> [(Range<Int>, Range<Int>)] {
        guard !w.isEmpty, !t.isEmpty else { return [] }
        let columns = t.count + 1, isEven = w.count == t.count && w.count <= 3
        var best = [Double](repeating: 0, count: (w.count + 1) * columns), choice = [(Int, Int)](repeating: (0, 0), count: best.count)
        for i in 0...w.count {
            for j in 0...t.count where i + j > 0 {
                var top = i > 0 ? best[(i - 1) * columns + j] : -1, step = (1, 0)
                if j > 0, best[i * columns + j - 1] > top { (top, step) = (best[i * columns + j - 1], (0, 1)) }
                for (a, b) in [(1, 1), (2, 1), (3, 1), (4, 1), (5, 1), (1, 2), (1, 3)] where a <= i && b <= j {
                    let said = heard[(t.lowerBound + j - b)..<(t.lowerBound + j)].joined(), wanted = tokens[(w.lowerBound + i - a)..<(w.lowerBound + i)].map(\.key).joined()
                    guard !said.isEmpty, !wanted.isEmpty else { continue }
                    let likeness = SequenceMatcher.ratio(said, wanted)
                    // The only words between the same two neighbours are the same words, however they were heard.
                    guard likeness >= (a + b > 2 ? 0.6 : 0.5) || isEven && a == 1 && b == 1 && i == j else { continue }
                    let value = best[(i - a) * columns + j - b] + max(likeness, 0.2) * Double(a + b) / 2
                    if value > top { (top, step) = (value, (a, b)) }
                }
                best[i * columns + j] = top
                choice[i * columns + j] = step
            }
        }
        var found: [(Range<Int>, Range<Int>)] = [], i = w.count, j = t.count
        while i > 0 || j > 0 {
            let (a, b) = choice[i * columns + j]
            if a > 0, b > 0 { found.append((w.lowerBound + i - a..<w.lowerBound + i, t.lowerBound + j - b..<t.lowerBound + j)) }
            i -= a; j -= b
        }
        return found.reversed()
    }
}
