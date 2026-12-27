import Foundation
import ProtokeDirector
import ProtokeProject

/// Hand timing over a fixed baseline, saved beside the song (`lyric_sync.Draft`).
///
/// Only the hand's changes are stored, with the checksum of the words they
/// belong to. Changes to other words are left alone and not applied.
public final class TimingDraft {
    public struct Failure: LocalizedError, Sendable {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static let shortest = 0.06
    public let path: String
    public let baseline: Timeline
    /// The timeline as it was given, line by line.
    let lines: PyValue
    let duration: PyValue
    let source: String
    /// The timeline these words were made from, when its hand timing should follow them:
    /// its checksum, where each of its words went, and the words that are only shown because they were timed.
    let earlier: PyDict?
    /// Words whose recognised timing is not good enough to highlight.
    let editable: [Int]
    /// nil means: shown, and deliberately not timed.
    private(set) var edits: Edits = Edits()

    struct Edits: Equatable {
        var order: [Int] = []
        var times: [Int: [PyValue]?] = [:]

        func contains(_ index: Int) -> Bool { times[index] != nil }
        subscript(index: Int) -> [PyValue]? { times[index] ?? nil }
        mutating func set(_ index: Int, _ value: [PyValue]?) {
            if times.updateValue(value, forKey: index) == nil { order.append(index) }
        }
        mutating func remove(_ index: Int) {
            times.removeValue(forKey: index)
            order.removeAll { $0 == index }
        }
        static func == (a: Edits, b: Edits) -> Bool {
            a.times.count == b.times.count && a.times.allSatisfy { key, value in
                guard let other = b.times[key] else { return false }
                switch (value, other) {
                case (nil, nil): return true
                case let (x?, y?): return PyValue.list(x).equals(.list(y))
                default: return false
                }
            }
        }
    }

    public init(path: String, lines: PyValue, duration: PyValue, earlier: PyDict? = nil) throws {
        guard let rows = lines.listValue else { throw Failure("The song's timing is damaged.") }
        self.path = path
        self.earlier = earlier
        self.lines = lines
        baseline = Timeline(try rows.map { line in
            guard let words = line.listValue else { throw Failure("The song's timing is damaged.") }
            return try words.map { word in
                guard let word = word.dictValue, word["start"]?.number != nil, word["end"]?.number != nil else { throw Failure("The song's timing is damaged.") }
                return word
            }
        })
        self.duration = duration
        source = FileIdentity.sha256(of: lines.dumpedSorted())
        editable = baseline.words.indices.filter { [words = baseline.words] in !words[$0].reliable }
        edits = readEdits()
    }

    private var words: [Word] { baseline.words }

    private func readEdits() -> Edits {
        let saved = readTable(path)
        var found = Edits()
        guard var rows = saved["edits"]?.dictValue, let from = saved["source"]?.string else { return found }
        if from != source {
            guard let earlier, earlier["source"]?.string == from, let places = earlier["places"]?.dictValue else { return found }
            rows = PyDict(rows.keys.compactMap { key in places[key]?.integer.map { (String($0), rows[key]!) } })
        }
        for index in words.indices {
            guard let times = rows[String(index)] else { continue }
            if times.isNone {
                found.set(index, nil)
            } else if let pair = times.listValue, pair.count == 2, let a = pair[0].finite, let b = pair[1].finite,
                      0 <= a, a <= b, b <= duration.number!, b - a + 1e-8 >= Self.shortest {
                found.set(index, pair)
            }
        }
        while true {
            let invalid = found.order.filter { index in
                guard let times = found[index] else { return false }
                let (low, high) = bounds(index, found)
                return times[0].number! < low.number! || times[1].number! > high.number!
            }
            if invalid.isEmpty { return found }
            invalid.forEach { found.remove($0) }
        }
    }

    var pending: Int? { editable.first { !edits.contains($0) } }

    /// The nearest word with a fixed time on one side, and that time.
    private func anchor(_ index: Int, _ stride: Int, _ edits: Edits) -> (Int?, PyValue, PyValue) {
        var offset = index + stride
        while words.indices.contains(offset) {
            if edits.contains(offset) {
                if let times = edits[offset] { return (offset, times[0], times[1]) }
            } else if words[offset].reliable {
                return (offset, words[offset]["start"]!, words[offset]["end"]!)
            }
            offset += stride
        }
        return (nil, duration, 0.0)
    }

    private func bounds(_ index: Int, _ edits: Edits) -> (PyValue, PyValue) {
        var (before, _, start) = anchor(index, -1, edits)
        let (_, end, _) = anchor(index, 1, edits)
        // A recognised word may begin before the previous one has ended.
        if words[index].reliable, let before, !edits.contains(before) { start = pyMin(start, words[index]["start"]!) }
        return (start, pyMin(end, duration))
    }

    func check(_ index: Int, revisit: Bool) throws {
        guard words.indices.contains(index) else { throw Failure("Choose a word from this song.") }
        guard revisit || index == pending else { throw Failure("This word is already reviewed. Reload the track to continue.") }
    }

    public func validate(_ index: Int, _ start: PyValue, _ end: PyValue, revisit: Bool = false) throws -> [PyValue] {
        try check(index, revisit: revisit)
        guard let a = start.finite, let b = end.finite else { throw Failure("Enter valid start and end times.") }
        let (low, high) = bounds(index, edits)
        guard a >= low.number!, b <= high.number!, b - a + 1e-8 >= Self.shortest else {
            throw Failure("Keep the word inside the available gap, at least 60 ms long.")
        }
        return [start, end]
    }

    /// Saves one word's time, or that it stays untimed (nil).
    public func save(_ index: Int, _ times: [PyValue]?, revisit: Bool = false) throws {
        let existing = readEdits()
        if existing != edits {
            edits = existing
            throw Failure("Timing was saved in another editor. Reload the track to continue.")
        }
        try check(index, revisit: revisit)
        let valid = try times.map { try validate(index, $0[0], $0[1], revisit: revisit) }
        var changed = edits
        changed.set(index, valid)
        let rows = PyDict(changed.order.map { (String($0), changed[$0].map(PyValue.list) ?? .none) })
        let kept = earlier?["kept"]?.ifTruthy.map { [("kept", $0)] } ?? []
        try writeAtomically(PyValue.dict(PyDict([("source", .str(source)), ("edits", .dict(rows))] + kept)).dumped(), toPath: path)
        edits = changed
    }

    /// The published words: anchors as they are, and untimed words spread between them.
    public func resolved(_ tentative: (index: Int, start: PyValue, end: PyValue)? = nil, revisit: Bool = false) throws -> Timeline {
        var edits = edits
        if let tentative { edits.set(tentative.index, try validate(tentative.index, tentative.start, tentative.end, revisit: revisit)) }
        var words = words
        for index in edits.order {
            if let times = edits[index] {
                words[index] = words[index].with(("start", times[0]), ("end", times[1]), ("timing_reliable", true), ("manual", true))
            } else {
                words[index] = words[index].with(("timing_reliable", false), ("manualUntimed", true))
            }
        }
        var index = 0
        while index < words.count {
            if words[index].reliable { index += 1; continue }
            var stop = index + 1
            while stop < words.count, !words[stop].reliable { stop += 1 }
            var start = index > 0 ? words[index - 1]["end"]! : words[index]["start"]!
            var end = stop < words.count ? words[stop]["start"]! : words[stop - 1]["end"]!
            (start, end) = (pyMin(start, duration), pyMin(pyMax(start, end), duration))
            let origin = start.number!, step = (end.number! - origin) / Double(stop - index)
            for offset in index..<stop {
                words[offset]["start"] = .float(origin + Double(offset - index) * step)
                words[offset]["end"] = offset + 1 == stop ? end : .float(origin + Double(offset - index + 1) * step)
            }
            index = stop
        }
        return Timeline(words: words, lines: baseline.lines)
    }

    /// What the Sync view needs to edit one word.
    public func focus(_ chosen: Int? = nil) throws -> PyValue {
        guard let index = chosen ?? pending else { return .none }
        try check(index, revisit: true)
        let (low, high) = bounds(index, edits)
        let left = anchor(index, -1, edits).0, right = anchor(index, 1, edits).0
        let words = try resolved().words, word = words[index]
        // Propose what is shown: an overlapping word is highlighted until the next begins.
        var start = pyMax(word["start"]!, low), end = pyMin(word["end"]!, high)
        if end.number! <= start.number! { (start, end) = (word["start"]!, word["end"]!) }
        return .dict(PyDict([
            ("index", .int(index)), ("text", word["text"] ?? .none), ("low", low), ("high", high), ("start", start), ("end", end),
            ("leftAnchor", left.map(PyValue.int) ?? .none), ("rightAnchor", right.map(PyValue.int) ?? .none),
            ("previous", index > 0 ? words[index - 1]["text"] ?? .none : ""),
            ("next", index + 1 < words.count ? words[index + 1]["text"] ?? .none : ""),
        ]))
    }
}
