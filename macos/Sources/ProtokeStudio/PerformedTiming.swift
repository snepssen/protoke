import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// What was sung, as an editable timeline (`performance_timing.project`).
///
/// The words and their edges come from recognition. The phoneme pass adds
/// sounds inside words, and words only where nothing else is sung.
enum PerformedTiming {
    /// 2 cut words that overlap a little. 3 keeps their measured ends and cuts only what is shown.
    static let version = 3
    private static let sameStart = 0.02, smallOverlap = 0.08

    /// A word on its way into the timeline, with the edges it was recognised with.
    private struct Placed {
        var word: Word, measured: (start: PyValue, end: PyValue)?
        init(_ word: Word, measured: Bool = false) { self.word = word; self.measured = measured ? (word["start"]!, word["end"]!) : nil }
        var edges: (start: Double, end: Double) { measured.map { ($0.start.number!, $0.end.number!) } ?? (word.start, word.end) }
    }

    /// Every word, each ending where the next begins. Hand timing stays exact.
    private static func withoutOverlaps(_ words: [Placed], others: [Word] = []) -> [Placed] {
        var result = words.stablySorted { $0.word.start < $1.word.start }
        for index in result.indices.dropLast() {
            let word = result[index].word, after = result[index + 1].word
            if word.end <= after.start || after.start - word.start < sameStart { continue }
            if !word.manual { result[index].word["end"] = after["start"]! }
            else if !after.manual, after.end - word.end >= sameStart { result[index + 1].word["start"] = word["end"]! }
        }
        let starts = others.map { ($0.start, $0["start"]!) }.stablySorted { $0.0 < $1.0 }, times = starts.map(\.0)
        for index in result.indices where !result[index].word.manual {
            let next = bisectLeft(times, result[index].word.start + sameStart)
            guard next < times.count else { continue }
            let over = result[index].word.end - times[next]
            if over > 0, over <= smallOverlap { result[index].word["end"] = starts[next].1 }
        }
        return result
    }

    private static func normalised(_ text: String) -> String {
        String(String.UnicodeScalarView(PythonText.casefold(text).unicodeScalars.filter { $0 != "_" && PythonText.isWord($0) }))
    }

    private static func isPlain(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) } }

    /// The spelling of each syllable, for words whose every vowel group is accounted for.
    static func pieces(_ text: String, syllables: Int) -> [String]? {
        guard isPlain(text), syllables >= 2, !text.lowercased().hasSuffix("e") else { return nil }
        let letters = Array(text), isVowel = letters.map { "aeiouyAEIOUY".contains($0) }
        var vowels: [Range<Int>] = []
        for index in letters.indices where isVowel[index] {
            if let last = vowels.last, last.upperBound == index { vowels[vowels.count - 1] = last.lowerBound..<index + 1 } else { vowels.append(index..<index + 1) }
        }
        guard vowels.count == syllables else { return nil }
        let ends = [0] + zip(vowels, vowels.dropFirst()).map { max($0.upperBound, $1.lowerBound - 1) } + [letters.count]
        return zip(ends, ends.dropFirst()).map { String(letters[$0..<$1]) }
    }

    /// - report: the phoneme pass's answer. Empty when it did not run.
    /// - raw: the recognised words.
    /// - baseline: the published words, which may be written lyrics.
    static func project(_ report: PyDict, raw: [Word], baseline: [Word], duration: PyValue, version: Int = version) throws -> (lines: [[Word]], summary: PyDict) {
        let acoustic = report["enhancement"]?["words"]?.listValue ?? [], events = report["performance"]?["events"]?.listValue ?? []
        let source = (report["lyrics"]?["lines"]?.listValue ?? []).flatMap { $0["words"]?.listValue ?? [] }, rate = report["sampleRate"]?.number ?? 16_000, length = duration.number!
        guard rate > 0 else { throw PreparedState.Unsupported("Invalid performance audio clock.") }
        struct Key: Hashable { let text: String, start: Double }
        var details: [Key: Word] = [:]
        func seconds(_ value: PyValue?) -> Double { (value?.number ?? 0) / rate }

        func detailed(_ word: Word) -> Word {
            let text = normalised(word.text)
            guard let record = [0, -0.001, 0.001].lazy.compactMap({ details[Key(text: text, start: pyRound(word.start + $0, 3))] }).first else { return word }
            var result = word
            for key in ["sourceWordIDs", "reportEventID", "supportedSyllables", "acousticPhones"] { if let value = record[key] { result[key] = value } }
            return result
        }

        var placed: [Word] = [], recovered: [Word] = [], primary: [String: PyValue] = [:]
        for event in events where ["matched", "partial"].contains(event["kind"]?.string) {
            if let ids = event["sourceWordIDs"]?.listValue, ids.count == 1, let id = ids[0].string { primary[id] = event["id"] ?? PyValue.none }
        }
        for (word, timing) in zip(source, acoustic) {
            guard let onset = timing["onset"], let offset = timing["offset"], onset.truthy, offset.truthy, let text = word["text"]?.string, let id = timing["id"]?.string else { continue }
            let start = seconds(onset["sample"]), end = seconds(offset["sample"]), sources = (onset["provenance"]?.string, offset["provenance"]?.string)
            let status = ["conflictingEvidence", "relocation", "suspectedTruncation"].contains(timing["review"]?.string) ? "provisional"
                : sources.0 == "preservedASR" && sources.1 == "preservedASR" ? "recognised" : "acoustic"
            var record = PyDict([
                ("text", .str(text)), ("start", .float(start)), ("end", .float(end)), ("sourceWordIDs", [.str(id)]), ("occurrenceID", .str("written:" + id)),
                ("reportEventID", primary[id] ?? .none), ("kind", "matched"), ("timingStatus", .str(status)),
                ("onsetSource", onset["provenance"] ?? .none), ("offsetSource", offset["provenance"] ?? .none),
            ])
            let syllables = timing["syllables"]?.listValue ?? []
            func syllable(_ text: String, _ row: PyValue) -> PyValue {
                .dict(PyDict([("text", .str(text)), ("start", .float(seconds(row["span"]?["start"]))), ("end", .float(seconds(row["span"]?["end"]))),
                              ("graphemes", .list(text.unicodeScalars.map { .str(String($0)) }))]))
            }
            if let pieces = pieces(text, syllables: syllables.count) { record["supportedSyllables"] = .list(zip(pieces, syllables).map(syllable)) }
            else if syllables.count == 1, isPlain(text) { record["supportedSyllables"] = [syllable(text, syllables[0])] }
            let phones = syllables.flatMap { $0["phones"]?.listValue ?? [] }.compactMap { phone -> PyValue? in
                guard let span = phone["span"] else { return nil }
                let a = seconds(span["start"]), b = seconds(span["end"])
                guard start <= a, a < b, b <= end else { return nil }
                return .dict(PyDict([("symbol", phone["expected"]?["symbol"] ?? .none), ("start", .float(a)), ("end", .float(b))]))
            }
            if !phones.isEmpty { record["acousticPhones"] = .list(phones) }
            placed.append(record)
            if let original = timing["baseline"]?["span"], original.truthy { details[Key(text: normalised(text), start: pyRound(seconds(original["start"]), 3))] = record }
            else { recovered.append(record) }
        }

        var timeline: [Placed] = []
        func place(_ start: Double) -> Int {
            var low = 0, high = timeline.count
            while low < high { let middle = (low + high) / 2; if timeline[middle].word.start < start { low = middle + 1 } else { high = middle } }
            return low
        }
        /// Adds a word where nothing else is sung. False when something is, nil when it is no span at all.
        @discardableResult
        func insert(_ item: Placed) -> Bool? {
            let start = item.word.start, last = pyMin(item.word["end"]!, duration), end = last.number!
            guard start >= 0, start < end else { return nil }
            let index = place(start)
            if index > 0, timeline[index - 1].word.end > start + 1e-8 { return false }
            if index < timeline.count, timeline[index].word.start < end - 1e-8 { return false }
            var added = item
            added.word["end"] = last
            timeline.insert(added, at: index)
            return true
        }
        let heard = Set(raw.map { pyRound($0.start, 3) })
        /// Adds a second voice: a word recognised beside another, not another spelling of it.
        func simultaneous(_ item: Placed) {
            let edges = item.edges
            guard version >= 3, item.word.start >= 0, item.word.start < min(edges.end, length) else { return }
            guard timeline.allSatisfy({ other in
                let its = other.edges
                return !(its.start < edges.end && its.end > edges.start) || heard.contains(pyRound(its.start, 3))
            }) else { return }
            timeline.insert(item, at: place(item.word.start))
        }

        let reliable = baseline.filter(\.reliable)
        for item in withoutOverlaps((reliable.isEmpty ? placed : reliable.map(detailed)).map { Placed($0, measured: true) }, others: raw) {
            let text = normalised(item.word.text), start = item.edges.start
            if insert(item) == false, !timeline.contains(where: { abs($0.edges.start - start) < sameStart && normalised($0.word.text) == text }) { simultaneous(item) }
        }
        if !reliable.isEmpty { for word in recovered { insert(Placed(word)) } }
        for event in events {
            guard let kind = event["kind"]?.string, kind == "added" || kind == "repeated", let text = event["text"], text.truthy else { continue }
            let start = seconds(event["span"]?["start"]), end = seconds(event["span"]?["end"]), ids = event["sourceWordIDs"]?.listValue ?? []
            // A corroborated repeated phrase can cover written words already given to that performance.
            // Its own timing is used then, so the repeat is neither lost nor shown twice.
            if kind == "repeated", event["unit"]?.string == "phrase", event["acousticSimilarity"]?.number ?? 0 >= 0.85, event["repeatOf"]?.truthy ?? false {
                let own = Set(ids.compactMap(\.string)), over = timeline.indices.filter { timeline[$0].word.start < end && timeline[$0].word.end > start }
                if !over.isEmpty, over.allSatisfy({ index in
                    let word = timeline[index].word, sources = word["sourceWordIDs"]?.listValue ?? []
                    return !sources.isEmpty && sources.allSatisfy { $0.string.map(own.contains) ?? false } && word["kind"]?.string == "matched" && !word.manual
                        && start <= word.start && word.end <= end + 0.025
                }) { timeline = timeline.indices.filter { !over.contains($0) }.map { timeline[$0] } }
            }
            insert(Placed(PyDict([("text", text), ("start", .float(start)), ("end", .float(end)), ("sourceWordIDs", .list(ids)), ("occurrenceID", event["id"] ?? .none),
                                  ("kind", .str(kind)), ("timingStatus", "acoustic")])))
        }
        // Recognition also carries what was sung but not written.
        if !reliable.isEmpty || report.isEmpty {
            for (index, observed) in withoutOverlaps(raw.map { Placed($0, measured: true) }).enumerated() {
                var item = observed
                item.word = item.word.with(("occurrenceID", .str("asr:\(index)")), ("kind", "observation"), ("timingStatus", "provisional"))
                let start = item.edges.start
                if insert(item) == false, !timeline.contains(where: { abs($0.edges.start - start) < sameStart }) { simultaneous(item) }
            }
        }
        guard !timeline.isEmpty else { return ([], PyDict([("unresolved", .int(source.isEmpty ? baseline.count : source.count)), ("provisional", 0)])) }

        let words = timeline.enumerated().map { index, item -> Word in
            var word = item.word
            if version >= 3, let measured = item.measured { word["start"] = measured.start; word["end"] = pyMin(measured.end, duration) }
            for key in ["supportedSyllables", "acousticPhones"] {
                guard let items = word[key]?.listValue else { continue }
                let kept = Presentation.inside(items, word["start"]!, word["end"]!)
                word[key] = kept.isEmpty ? nil : .list(kept)
            }
            for (key, value) in [("occurrenceID", "baseline:\(index)"), ("kind", "matched"), ("timingStatus", "recognised")] where !word.contains(key) { word[key] = .str(value) }
            return word
        }
        func count(_ key: String, _ value: String) -> PyValue { .int(words.count { $0[key]?.string == value }) }
        let summary = PyDict([
            ("unresolved", .int(acoustic.isEmpty ? baseline.count { !$0.reliable && $0["timing_reliable"] == .bool(false) } : acoustic.count { !($0["onset"]?.truthy ?? false) })),
            ("provisional", count("timingStatus", "provisional")), ("added", count("kind", "added")), ("repeated", count("kind", "repeated")),
            ("fragments", .int(events.count { ["unidentified", "possibleEcho"].contains($0["kind"]?.string) || !($0["text"]?.truthy ?? false) })),
            ("syllables", .int(words.reduce(0) { $0 + ($1["supportedSyllables"]?.listValue?.count ?? 0) })),
        ])
        return (LyricLayout.group(words, Array(words.indices), maxChars: 56, maxWords: 8).map { $0.map { words[$0] } }, summary)
    }

    /// The recogniser's own words as an editable timeline. Corrections made to an earlier version of it stay with that version.
    static func observed(_ path: String, raw: [Word], duration: PyValue) throws -> TimingDraft? {
        var drafts: [TimingDraft] = []
        for version in [version, 2] {
            let lines = try project(PyDict(), raw: raw, baseline: raw, duration: duration, version: version).lines
            if !lines.isEmpty { drafts.append(try TimingDraft(path: path, lines: value(lines), duration: duration)) }
        }
        return drafts.first { !$0.edits.order.isEmpty } ?? drafts.first
    }

    static func value(_ lines: [[Word]]) -> PyValue { .list(lines.map { .list($0.map(PyValue.dict)) }) }
}
