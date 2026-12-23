import Foundation
import ProtokeDirector
import ProtokePerformance
import ProtokeProject

/// Written lyrics with the times of the recognised words (`lyrics_align.align_words`).
/// Words nobody can place carry reading bounds only and are never highlighted.
enum LyricAlignment {
    struct Result { var lines: [[Word]], written: Int, matched: Int }

    static func align(_ heard: [Word], to lines: [String]) -> Result {
        let written = lines.enumerated().flatMap { row, line in LyricSheet.words(line).map { (text: $0, line: row) } }
        let rows = heard.count, columns = written.count
        guard columns > 0 else { return Result(lines: [], written: 0, matched: 0) }

        // Lyrics repeat, so each pair of spellings is compared once.
        var ids: [String: Int] = [:], spellings: [String] = []
        func id(_ text: String) -> Int {
            let key = normalised(text)
            if let known = ids[key] { return known }
            ids[key] = spellings.count
            spellings.append(key)
            return spellings.count - 1
        }
        let a = heard.map { id($0.text) }, b = written.map { id($0.text) }, count = spellings.count
        var known = [Double](repeating: -1, count: count * count)
        func similarity(_ x: Int, _ y: Int) -> Double {
            let at = x * count + y
            if known[at] < 0 { known[at] = x == y ? 1 : spellings[x].isEmpty || spellings[y].isEmpty ? 0 : SequenceMatcher.ratio(spellings[x], spellings[y]) }
            return known[at]
        }

        // Steps: 1 pairs two words, 2 leaves out a heard one, 3 a written one.
        let gap = -0.45, width = columns + 1
        var above = (0...columns).map { Double($0) * gap }, steps = [UInt8](repeating: 3, count: (rows + 1) * width)
        above[0] = 0
        for i in stride(from: 1, through: rows, by: 1) {
            var row = [Double](repeating: 0, count: width)
            row[0] = Double(i) * gap
            steps[i * width] = 2
            for j in 1...columns {
                let pair = above[j - 1] + (similarity(a[i - 1], b[j - 1]) * 2 - 1), up = above[j] + gap, left = row[j - 1] + gap
                (row[j], steps[i * width + j]) = pair >= up && pair >= left ? (pair, 1) : up >= left ? (up, 2) : (left, 3)
            }
            above = row
        }
        var match = [Int?](repeating: nil, count: columns), i = rows, j = columns
        while i > 0 || j > 0 {
            switch steps[i * width + j] {
            case 1:
                if similarity(a[i - 1], b[j - 1]) >= 0.8 { match[j - 1] = i - 1 }
                i -= 1; j -= 1
            case 2: i -= 1
            default: j -= 1
            }
        }

        // A few words cannot time a line that was mostly missed, and a long jump inside
        // a line joins two different repetitions of it.
        var offset = 0
        for line in lines {
            let end = offset + LyricSheet.words(line).count, anchors = match[offset..<end].compactMap { $0 }
            let split = zip(anchors, anchors.dropFirst()).contains { $1 > $0 + 1 && heard[$1].start - heard[$0].end > 2 }
            if anchors.count * 2 < end - offset || split { for index in offset..<end { match[index] = nil } }
            offset = end
        }

        var words = [Word?](repeating: nil, count: columns), last = 0.0, matched = 0
        func word(_ index: Int, _ start: Double, _ end: Double) -> Word { PyDict([("text", .str(written[index].text)), ("start", .float(start)), ("end", .float(end))]) }
        for (index, source) in match.enumerated() {
            guard let source else { continue }
            let start = max(last, heard[source].start), end = heard[source].end
            guard end - start >= 0.05 else { continue }
            words[index] = word(index, start, end)
            last = end
            matched += 1
        }
        var from = 0
        while from < columns {
            if words[from] != nil { from += 1; continue }
            var to = from
            while to < columns, words[to] == nil { to += 1 }
            // These bounds pace the pages. Nothing treats them as moments that words are sung.
            let before = from > 0 ? words[from - 1]!.end : nil, after = to < columns ? words[to]!.start : nil, span = 0.45 * Double(to - from)
            let start = before ?? after.map { max(0, $0 - span) } ?? heard.first?.start ?? 0
            var end = after ?? start + span
            if after == nil, before == nil, let final = heard.last { end = max(start + span, final.end) }
            let step = (end - start) / Double(to - from)
            for index in from..<to {
                words[index] = word(index, start + Double(index - from) * step, index + 1 == to ? end : start + Double(index - from + 1) * step).with(("timing_reliable", false))
            }
            from = to
        }
        var result: [[Word]] = [], line: Int?
        for (index, word) in words.enumerated() {
            if written[index].line != line { result.append([]); line = written[index].line }
            result[result.count - 1].append(word!)
        }
        return Result(lines: result, written: columns, matched: matched)
    }

    private static func normalised(_ word: String) -> String {
        String(String.UnicodeScalarView(PythonText.casefold(PythonText.nfkc(word)).unicodeScalars.filter { PythonText.isWord($0) || $0 == "'" }))
    }
}
