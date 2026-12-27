import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// How published words become what is highlighted. None of this changes the
/// published words or the evidence: each step makes a copy for display.
enum Presentation {
    /// Words closer together than this start as one, so only the first is shown.
    static let sameStart = 0.02
    static let modes: Set<String> = ["word", "syllable", "sound", "adaptive"]

    // MARK: One highlight at a time (performance_timing.display)

    /// Cuts each word where the next begins. Hand timing stays exact. Answers nil when nothing overlaps.
    static func display(_ words: [Word]) -> [Word]? {
        var changes: [Int: Word] = [:]
        let order = words.indices.filter { words[$0].reliable }.stablySorted { words[$0].start < words[$1].start }
        var last: Int?
        for source in order {
            let word = words[source]
            if let last, (changes[last] ?? words[last]).end > word.start + 1e-8 {
                let shown = changes[last] ?? words[last], fixed = words[last].manual
                if !fixed, word.start - shown.start >= sameStart {
                    changes[last] = cut(shown, shown["start"]!, word["start"]!)
                } else if fixed, word.manual {
                    // Two hand-set words: the renderer takes them in turn.
                } else if fixed, word.end - shown.end >= sameStart {
                    changes[source] = cut(word, shown["end"]!, word["end"]!)
                } else if word.manual {             // hand timing wins the shared moment
                    changes[last] = shown.with(("end", shown["start"]!), ("timing_reliable", false))
                } else {                            // sung at the same moment: readable, not highlighted
                    changes[source] = word.with(("end", word["start"]!), ("timing_reliable", false))
                    continue
                }
            }
            last = source
        }
        return changes.isEmpty ? nil : words.indices.map { changes[$0] ?? words[$0] }
    }

    private static func cut(_ word: Word, _ start: PyValue, _ end: PyValue) -> Word {
        var result = word.with(("start", start), ("end", end))
        for key in ["supportedSyllables", "acousticPhones", "supportedGroups"] {
            guard let items = result[key]?.listValue else { continue }
            let kept = inside(items, start, end)
            result[key] = kept.isEmpty ? nil : .list(kept)
        }
        return result
    }

    static func inside(_ items: [PyValue], _ start: PyValue, _ end: PyValue) -> [PyValue] {
        items.compactMap { item in
            guard let row = item.dictValue, let a = row["start"], let b = row["end"] else { return nil }
            let low = pyMax(a, start), high = pyMin(b, end)
            return high.number! - low.number! > 1e-4 ? .dict(row.with(("start", low), ("end", high))) : nil
        }
    }

    // MARK: Imported sound timing (karaoke_timing)

    /// The published overlay beside the song, when it belongs to this recording.
    static func overlay(for audio: String, identity: () -> String?) -> PyDict? {
        let path = PythonPath.replacingSuffix(PythonPath.resolved(audio), with: ".phonetics.json")
        guard let overlay = readTable(path, limit: 32 * 1024 * 1024)["karaoke"]?.dictValue,
              overlay["version"]?.number == 1, let mode = overlay["mode"]?.string, ["word", "syllable", "progressive"].contains(mode),
              let sum = overlay["audioSHA256"]?.string, sum == identity(), overlay["words"]?.listValue != nil else { return nil }
        return overlay
    }

    private static func seconds(_ value: PyValue?) -> Double? { value?.finite.flatMap { $0 >= 0 ? $0 : nil } }

    /// Parts of a word as display cues, or none when they do not spell and span it exactly.
    static func units(_ items: PyValue?, _ word: Word, _ mode: String) -> [PyValue] {
        guard let items = items?.listValue, !items.isEmpty, items.count <= min(32, word.text.scalarCount) else { return [] }
        var combined = "", previous = word.start
        for item in items {
            guard let text = item["text"]?.string, !text.isEmpty, let start = seconds(item["start"]), let end = seconds(item["end"]),
                  previous - 1e-8 <= start, start < end, end <= word.end + 1e-8 else { return [] }
            combined += text
            previous = end
        }
        guard same(combined, word.text) else { return [] }
        let scalars = Array(combined.unicodeScalars)
        func slice(_ range: Range<Int>) -> PyValue {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[range])
            return .str(String(view))
        }
        var cues: [PyValue] = [], offset = 0
        for item in items {
            let text = item["text"]!.string!, start = pyRoundInt(item["start"]!.number! * 100), end = pyRoundInt(item["end"]!.number! * 100)
            if start >= end { return [] }
            var clusters = [text]
            // Progress through whole, user-written graphemes. Only this display
            // interpolation uses uniform subdivisions.
            if mode == "progressive", let written = item["graphemes"]?.listValue, !written.isEmpty {
                let parts = written.compactMap(\.string)
                if parts.count == written.count, parts.allSatisfy({ !$0.isEmpty }), same(parts.joined(), text) { clusters = parts }
            }
            var active = offset
            for i in clusters.indices {
                let low = start + (end - start) * i / clusters.count, high = start + (end - start) * (i + 1) / clusters.count
                active += clusters[i].scalarCount
                guard low < high else { continue }
                cues.append(.dict(PyDict([("start", .float(Double(low) / 100)), ("end", .float(Double(high) / 100)), ("prefix", slice(0..<offset)),
                                          ("active", slice(offset..<active)), ("suffix", slice(active..<scalars.count))])))
            }
            offset += text.scalarCount
        }
        return cues
    }

    /// The words with an overlay's approved times and syllables, or nil when none applied.
    static func applying(_ overlay: PyDict, to words: [Word], duration: Double) -> [Word]? {
        guard duration.isFinite, duration >= 0 else { return nil }
        var result = words, used: Set<Int> = []
        let mode = overlay["mode"]!.string!
        for saved in overlay["words"]!.listValue! {
            guard let saved = saved.dictValue, let i = saved["index"]?.integer, words.indices.contains(i), !used.contains(i) else { continue }
            let source = words[i], reliable = source.reliable
            guard let text = saved["text"]?.string, same(source.text, text), saved["baselineReliable"]?.truth == reliable,
                  !source.flag("manualUntimed"), saved["baselineManual"]?.truth == source.manual,
                  let baseline = saved["baselineMicroseconds"]?.listValue, baseline.count == 2,
                  baseline[0].number == even(source.start * 1_000_000), baseline[1].number == even(source.end * 1_000_000) else { continue }
            var word = source
            let starts = saved.contains("approvedStart"), ends = saved.contains("approvedEnd")
            if !source.manual, starts || ends, reliable || (starts && ends) {
                let start = saved.get("approvedStart", word["start"]!), end = saved.get("approvedEnd", word["end"]!)
                let previous = result[..<i].last(where: \.reliable)?.end ?? 0
                let following = result[(i + 1)...].first(where: \.reliable)?.start ?? duration
                let lower = reliable ? pyMin(previous, word.start) : previous, upper = reliable ? pyMax(following, word.end) : following
                if let a = seconds(start), let b = seconds(end), lower - 1e-8 <= a, b <= pyMin(upper, duration) + 1e-8, b - a >= 0.06 - 1e-8 {
                    word = word.with(("start", start), ("end", end), ("timing_reliable", true))
                }
            }
            if mode != "word", word.reliable {
                let units = units(saved["syllables"], word, mode)
                if !units.isEmpty { word["karaokeUnits"] = .list(units) }
            }
            if !PyValue.dict(word).equals(.dict(source)) {
                result[i] = word
                used.insert(i)
            }
        }
        return used.isEmpty ? nil : result
    }

    // MARK: A stable policy per phrase (performance_timing.presentation)

    /// Measured groups the editor approved, or supported syllables.
    static func measuredUnits(_ word: Word) -> (items: [PyValue], group: Bool) {
        let status = (word["timingStatus"] ?? word["status"])?.string
        guard !word.manual, word.reliable, !["manuallyLocked", "manuallyVerified", "deliberatelyUntimed"].contains(status) else { return ([], false) }
        let groups = word["supportedGroups"]?.listValue ?? []
        if !groups.isEmpty, same(groups.map { $0["text"]?.string ?? "" }.joined(), word.text),
           groups.allSatisfy({ group in
               guard group["verified"]?.truth == true, group["source"]?.string == "manual", let a = group["start"]?.number, let b = group["end"]?.number else { return false }
               return word.start <= a && a < b && b <= word.end
           }), zip(groups, groups.dropFirst()).allSatisfy({ $0["end"]!.number! <= $1["start"]!.number! }) { return (groups, true) }
        return (word["supportedSyllables"]?.listValue ?? [], false)
    }

    static func policy(_ timeline: Timeline, mode: String, fps: Double = 60) -> Timeline {
        var words = timeline.words
        let lines = timeline.lines ?? LyricLayout.group(timeline.words, Array(timeline.words.indices))
        for line in lines {
            let timed = line.filter { timeline.words[$0].reliable }
            guard let first = timed.first, let last = timed.last else { continue }
            let span = timeline.words[last].end - timeline.words[first].start
            let brief = timed.count { (timeline.words[$0].end - timeline.words[$0].start) * fps < 4 }
            let dense = timed.count >= 3 && span > 0 && (Double(timed.count) / span >= 7 || brief * 2 >= timed.count)
            for index in timed {
                let word = timeline.words[index], (items, group) = measuredUnits(word), seconds = word.end - word.start
                let workable = !items.isEmpty && items.allSatisfy { (($0["end"]?.number ?? 0) - ($0["start"]?.number ?? 0)) * fps >= 4 }
                var choice = mode
                if mode == "adaptive" {
                    choice = dense ? "phrase" : workable && seconds >= 0.65 ? "progressive" : workable && items.count > 1 ? "syllable" : "word"
                }
                var value = word.with(("presentation", .str(choice)))
                if choice == "syllable" || choice == "progressive", !word.manual, workable {
                    let cues = units(.list(items), word, group ? "syllable" : choice)
                    if cues.isEmpty { value["presentation"] = "word" } else { value["karaokeUnits"] = .list(cues) }
                }
                words[index] = value
            }
        }
        return Timeline(words: words, lines: lines)
    }

    // MARK: The qualified acoustic projection (acoustic_pilot)

    private struct Key: Hashable {
        let text: [UInt8], start: Int, end: Int
        init(_ text: String, _ start: Int, _ end: Int) { self.text = Array(text.utf8); self.start = start; self.end = end }
        init?(_ word: Word, rate: Double) {
            guard let a = word["start"]?.finite, let b = word["end"]?.finite, let text = word["text"]?.string else { return nil }
            self.init(text, pyRoundInt(a * rate), pyRoundInt(b * rate))
        }
    }

    static let soundTiming = "protoke.word-sounds.projection/2"

    /// Sound timing's parts in a word that now ends sooner. A last part too short to see joins the one before it.
    private static func kept(_ parts: [PyValue], until end: Int, rate: Double, mode: String) -> [PyValue] {
        var parts = parts
        let least = mode == "adaptive" ? 4.0 / 60 : 0.034
        while parts.count > 1, let last = parts.last?.dictValue, let start = last["startSample"]?.integer, Double(end - start) / rate < least {
            parts.removeLast()
            guard let before = parts.last?.dictValue, let text = before["text"]?.string, let more = last["text"]?.string else { return [] }
            parts[parts.count - 1] = .dict(before.with(("text", .str(text + more)), ("endSample", last["endSample"] ?? .none)))
        }
        return parts.count > 1 ? parts : []
    }

    /// The projection for the words as displayed. Ownership was decided on the published words,
    /// whose ends may reach into the next word. A word that loses a whole unit has no sub-word highlight.
    static func shown(_ projection: PyDict?, published: [Word], displayed: [Word]?) -> PyDict? {
        guard let projection, let displayed, let rate = projection["masterRate"]?.number else { return projection }
        var changed: [Key: Word] = [:]
        for (word, visible) in zip(published, displayed) where word != visible {
            if let key = Key(word, rate: rate) { changed[key] = visible }
        }
        let timed = projection["schema"]?.string == soundTiming
        var entries: [PyValue] = []
        for item in projection["words"]?.listValue ?? [] {
            guard let entry = item.dictValue, let text = entry["text"]?.string, let from = entry["startSample"]?.integer, let to = entry["endSample"]?.integer,
                  let visible = changed[Key(text, from, to)] else { entries.append(item); continue }
            let start = pyRoundInt(visible.start * rate), end = pyRoundInt(visible.end * rate)
            guard start == from, visible["timing_reliable"]?.truth ?? true == true else { continue }
            var modes = PyDict()
            for key in entry["presentation"]?.dictValue?.keys ?? [] {
                let whole = entry["presentation"]![key]!.listValue ?? [], parts = timed ? kept(whole, until: end, rate: rate, mode: key) : whole
                guard !parts.isEmpty, parts.allSatisfy({ ($0["startSample"]?.integer ?? .max) < end }) else { continue }
                modes[key] = .list(parts.map { part in .dict(part.dictValue!.with(("endSample", .int(min(part["endSample"]?.integer ?? end, end))))) })
            }
            entries.append(.dict(entry.with(("endSample", .int(end)), ("presentation", .dict(modes)))))
        }
        return projection.with(("words", .list(entries)))
    }

    static func wordOnly(_ words: [Word]) -> [Word] {
        words.map { $0.contains("karaokeUnits") || $0["presentation"]?.string == "phrase" ? $0.with(("karaokeUnits", []), ("presentation", "word")) : $0 }
    }

    static func pilot(_ words: [Word], _ snapshot: PyDict?, mode: String) -> [Word] {
        if mode == "word" { return wordOnly(words) }
        guard let snapshot, !snapshot.isEmpty, modes.contains(mode), let rate = snapshot["masterRate"]?.number else { return words }
        let keys = words.map { Key($0, rate: rate) }
        var counts: [Key: Int] = [:], rows: [Key: PyDict] = [:], duplicates: Set<Key> = []
        for case let key? in keys { counts[key, default: 0] += 1 }
        for item in snapshot["words"]?.listValue ?? [] {
            guard let entry = item.dictValue, let text = entry["text"]?.string, let start = entry["startSample"]?.integer, let end = entry["endSample"]?.integer else { continue }
            let key = Key(text, start, end)
            if rows.updateValue(entry, forKey: key) != nil { duplicates.insert(key) }
        }
        // Resolve at the local word. A weak spelling mapping leaves the ordinary word
        // or an already approved syllable path in place for this word only.
        // Sound timing says itself where nothing finer is worth showing, so its adaptive choice is final.
        let settled = snapshot["schema"]?.string == soundTiming
        let order = mode == "adaptive" ? (settled ? ["adaptive"] : ["adaptive", "sound", "syllable"]) : mode == "sound" ? ["sound", "syllable"] : ["syllable"]
        return words.indices.map { i in
            let word = words[i]
            guard let key = keys[i], let entry = rows[key], !duplicates.contains(key), counts[key] == 1, !word.manual, !word.flag("manualUntimed"),
                  word["timing_reliable"]?.truth ?? !word.contains("timing_reliable"), let choices = entry["presentation"]?.dictValue else { return word }
            for candidate in order {
                guard let spans = choices[candidate]?.listValue, 1 < spans.count, spans.count <= 32 else { continue }
                var units: [PyValue] = [], previous = key.start
                for (index, part) in spans.enumerated() {
                    guard part["startKind"]?.string == (index == 0 ? "published-word" : "observed-internal"),
                          let a = part["startSample"]?.integer, let b = part["endSample"]?.integer, previous == a, a < b, b <= key.end,
                          let text = part["text"]?.string, !text.isEmpty else { break }
                    // The outer edges are the word's own. Music-model starts fall between
                    // samples, so their rounded copies can lie just outside the word.
                    units.append(.dict(PyDict([("text", .str(text)), ("start", index == 0 ? word["start"]! : .float(Double(a) / rate)),
                                               ("end", index == spans.count - 1 && b == key.end ? word["end"]! : .float(Double(b) / rate))])))
                    previous = b
                }
                guard units.count == spans.count, previous == key.end else { continue }
                // The subtitle renderer and the Sync view share centisecond display
                // units. The acoustic snapshot keeps the original samples.
                let cues = self.units(.list(units), word, "syllable")
                if cues.count > 1 { return word.with(("karaokeUnits", .list(cues)), ("presentation", .str(candidate))) }
            }
            return word
        }
    }
}
