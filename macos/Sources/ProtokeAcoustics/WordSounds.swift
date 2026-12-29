#if canImport(Accelerate)
import Foundation
import ProtokePhonetics

/// Sounds and syllables inside words whose timing is already known. Experimental, and off unless asked for.
///
/// Word edges are never changed. What is measured carries no spelling; letters come last and only where the
/// spelling allows one answer. Every inner edge says how it was found: `measured` (a change is heard there),
/// `inferred` (the sounds around it place it) or `interpolated` (only usual lengths do; never displayed).
/// The Python reference is `research/e47/sounds47.py`.
public struct WordSounds {
    public enum Failure: LocalizedError {
        case model, words, speech
        public var errorDescription: String? {
            switch self {
            case .model: "The model for sounds inside words is missing or not the expected one."
            case .words: "The list of words cannot be read."
            case .speech: "eSpeak NG could not pronounce the words."
            }
        }
    }

    public struct Word: Codable, Sendable {
        public let text: String, start: Double, end: Double
        public let locked: Bool?, language: String?
        /// Phones to use instead of asking eSpeak. The app sends an empty list for a word that has to stay whole.
        public let sounds: [String]?
        public init(text: String, start: Double, end: Double, locked: Bool? = nil, language: String? = nil, sounds: [String]? = nil) {
            (self.text, self.start, self.end, self.locked, self.language, self.sounds) = (text, start, end, locked, language, sounds)
        }
    }
    public struct Sound: Encodable {
        public let ipa: String, family: String, start: Double, end: Double, likely30: Double, range80: [Double], heard: Double, origin: String
        /// The dictionary has this sound, but it was probably not made. Its times then only say where it would be.
        public internal(set) var missing = false
    }
    public struct Cut: Encodable {
        public let sound: Int, level: String, time: Double, confidence: Double, origin: String, letter: Int?
        /// Above the limit for its level. Whether it is drawn also depends on the letters and on the time around it.
        let sure: Bool
        public internal(set) var used: Bool

        enum Keys: String, CodingKey { case sound, level, time, confidence, origin, letter, sure, used }
        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(sound, forKey: .sound)
            try c.encode(level, forKey: .level)
            try c.encode(time, forKey: .time)
            try c.encode(confidence, forKey: .confidence)
            try c.encode(origin, forKey: .origin)
            try c.encodeIfPresent(letter, forKey: .letter)
            try c.encode(sure, forKey: .sure)
            try c.encode(used, forKey: .used)
        }
    }
    public struct Segment: Encodable { public let text: String, start: Double, end: Double }
    public struct Row: Encodable {
        public let text: String, start: Double, end: Double, locked: Bool
        public var sounds: [Sound] = [], cuts: [Cut] = [], display = "word", segments: [Segment] = []
    }
    public struct Track: Encodable { public let step: Double, pitchHz: [Double], levelDB: [Double] }
    public struct Part: Encodable { let text: String, startSample: Int, endSample: Int, startKind: String }
    public struct Shown: Encodable { let text: String, startSample: Int, endSample: Int, presentation: [String: [Part]] }
    /// The words that can be divided, in the form the lyric display and the face already read.
    public struct Projection: Encodable {
        let schema = "protoke.word-sounds.projection/2", policy = "confident-cuts/2"
        let masterRate: Int, audioSHA256: String, laneSHA256: String, modelSHA256: String, wordInputSHA256: String, words: [Shown]
    }
    public struct Timeline: Encodable {
        public let schema = "protoke.word-sounds/4", experimental = true
        public let method: String, words: [Row], unnamed: [[Double]], voicing: [[Double]], track: Track
        public var projection: Projection?
    }

    let model: WordSoundsModel
    /// The shortest part the picture can show for certain (two frames at 60 fps, whatever the rounding), and the shortest
    /// one that can be read as a step of its own (four frames, as the ordinary highlighting asks).
    static let shortest = 0.034, readable = 4.0 / 60

    public init(model file: URL) throws { model = try .load(file) }
    init(_ model: WordSoundsModel) { self.model = model }

    // MARK: Pronunciation

    /// eSpeak's sounds and their kinds for each word; the same sound twice in a row is one.
    func pronounce(_ words: [String], language: String, espeak: URL) throws -> [String: [(ipa: String, kind: String)]] {
        func clean(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil || "_'’-".unicodeScalars.contains($0) }))
        }
        func sounds(_ line: String) -> [(String, String)] {
            var out: [(String, String)] = []
            let bare = line.unicodeScalars.split { $0 == "_" || $0.properties.isWhitespace }
            for part in bare {
                let ipa = String(String.UnicodeScalarView(part.filter { $0 != "ˈ" && $0 != "ˌ" }))
                if let kind = model.kind(ipa), out.last?.0 != ipa { out.append((ipa, kind)) }
            }
            return out
        }
        let distinct = Array(Set(words.map(clean).filter { !$0.isEmpty })).sorted()
        var said: [String: [(String, String)]] = [:]
        // One word per run, a few at a time: read as a list, eSpeak lets words influence each other.
        let lock = NSLock(), environment = ESpeakPhonemizer.environment(for: espeak)
        nonisolated(unsafe) var lines: [String: String] = [:], failed = false
        DispatchQueue.concurrentPerform(iterations: distinct.count) { i in
            // Through its input: macOS decomposes accented letters in arguments, and eSpeak then reads "på" as "pa".
            let process = Process(), pipe = Pipe(), input = Pipe()
            process.executableURL = espeak
            process.environment = environment
            process.arguments = ["-q", "--ipa", "--sep=_", "-b", "1", "-v", language, "--stdin"]
            process.standardInput = input
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { lock.withLock { failed = true }; return }
            input.fileHandleForWriting.write(Data((distinct[i].precomposedStringWithCanonicalMapping + "\n").utf8))
            try? input.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            lock.withLock { if process.terminationStatus == 0 { lines[distinct[i]] = String(decoding: data, as: UTF8.self) } else { failed = true } }
        }
        if failed { throw Failure.speech }
        try Task.checkCancellation()
        for (word, line) in lines { said[word] = sounds(line) }
        return Dictionary(words.map { ($0, said[clean($0)] ?? []) }) { first, _ in first }
    }

    // MARK: Syllables

    private static let ranks = ["ah": 0, "t": 1, "ch": 1, "s": 2, "f": 2, "h": 2, "dh": 2, "n": 3, "l": 4, "w": 5]

    /// For each sound after the first: does a syllable start there, does the kind of sound change there.
    static func levels(_ said: [String]) -> [(syllable: Bool, sound: Bool)] {
        let rank = said.map { ranks[$0] ?? 0 }, heads = said.indices.filter { rank[$0] == 0 }
        func onset(_ range: Range<Int>) -> Int {
            var best = 0
            for i in range.reversed() {
                let count = range.upperBound - i, from = count > 1 && said[i] == "s" && [1, 3].contains(rank[i + 1]) ? i + 1 : i
                if (from..<range.upperBound).dropLast().contains(where: { rank[$0] >= rank[$0 + 1] }) { break }
                best = count
            }
            return best
        }
        let cuts = Set(zip(heads, heads.dropFirst()).map { u, v in v - onset((u + 1)..<v) })
        return said.indices.dropFirst().map { (cuts.contains($0), said[$0] != said[$0 - 1]) }
    }

    // MARK: One word

    static func origin(_ time: Double, _ near: Double, _ edges: [Double]) -> String {
        guard near >= 0.3 else { return "interpolated" }
        let i = Int((time / WordSoundsEvidence.hop).rounded(.toNearestOrEven)), a = max(0, i - 3), b = min(edges.count, i + 4)
        return a < b && edges[a..<b].contains { $0 > 0 } ? "measured" : "inferred"
    }

    func confidence(_ level: String, near: Double, crowding: Double, left: Double, right: Double) -> Double {
        let c = min(0.99, max(0.01, near)), signs = [1, log(c / (1 - c)), crowding, left, right, min(left, right)]
        return 1 / (1 + exp(-zip(signs, model.trust[level]!.weights).reduce(0) { $0 + $1.0 * $1.1 }))
    }

    private static func round4(_ v: Double) -> Double { (v * 10_000).rounded(.toNearestOrEven) / 10_000 }

    func row(_ word: Word, _ sounds: [(ipa: String, kind: String)], before: String?, after: String?, english: Bool, _ alignment: WordSoundsAlignment,
             phones: WordSoundsPhones? = nil, left: WordSoundsFacts.Neighbour? = nil, right: WordSoundsFacts.Neighbour? = nil) -> Row {
        var row = Row(text: word.text, start: word.start, end: word.end, locked: word.locked ?? false)
        row.segments = [Segment(text: word.text, start: word.start, end: word.end)]
        let said = sounds.map(\.kind), n = said.count, edges = alignment.evidence.edges
        guard n > 1, word.end - word.start >= 0.02 * Double(n), let place = alignment.place(said, word.start, word.end, before: before, after: after) else { return row }
        func range(_ q: [Double]) -> [Double] {
            let whole = max(q.reduce(0, +), 1e-12)
            return [0.1, 0.9].map { share in
                var sum = 0.0
                for (i, v) in q.enumerated() { sum += v; if sum / whole >= share { return Self.round4(place.times[i]) } }
                return Self.round4(place.times.last!)
            }
        }
        row.sounds = (0..<n).map { k in
            Sound(ipa: sounds[k].ipa, family: model.families[said[k]]!, start: Self.round4(place.at[k]), end: Self.round4(place.at[k + 1]), likely30: Self.round4(place.near[k]),
                  range80: range(place.belief[k]), heard: Self.round4(place.heard[k]), origin: Self.origin(place.at[k], place.near[k], edges))
        }
        let judged = phones.flatMap { phones in
            model.performed?.judge(WordSoundsFacts(alignment: alignment, phones: phones).rows(sounds, word.start, word.end, place, left: left, right: right), said)
        }
        let letters = english ? WordSoundsSpelling.letters(word.text, sounds.map(\.ipa), rules: model.spelling) : [:]
        for (index, level) in Self.levels(said).enumerated() where level.syllable || level.sound {
            let k = index + 1, name = level.syllable ? "syllable" : "sound", time = place.at[k]
            let sure = judged?.sure[k] ?? confidence(name, near: place.near[k], crowding: place.crowding, left: place.heard[k - 1], right: place.heard[k])
            row.cuts.append(Cut(sound: k, level: name, time: Self.round4(time), confidence: Self.round4(sure), origin: Self.origin(time, place.near[k], edges), letter: letters[k],
                                sure: sure >= (judged == nil ? model.trust[name]!.limit : model.performed!.limit), used: false))
        }
        for i in Self.chosen(row, .adaptive) { row.cuts[i].used = true }
        if let judged {
            let shown = Set(Self.chosen(row, .sound).map { row.cuts[$0].sound })
            for k in 0..<n { row.sounds[k].missing = judged.missing[k] && !shown.contains(k) }
        }
        row.segments = Self.segments(row, .adaptive)
        if row.segments.count > 1 { row.display = row.cuts.contains { $0.used && $0.level == "sound" } ? "sound" : "syllable" }
        return row
    }

    // MARK: What is drawn

    enum Mode { case syllable, sound, adaptive }

    /// The cuts one kind of highlighting draws. Syllables come first and sounds only where they fit between them, so a
    /// sound never costs a syllable. `adaptive` divides further only where every part is long enough to be read.
    static func chosen(_ row: Row, _ mode: Mode) -> [Int] {
        let length = row.text.count
        var taken = [Int]()
        func add(_ level: String, _ least: Double) {
            for (i, cut) in row.cuts.enumerated() where cut.level == level && cut.sure && cut.origin != "interpolated" {
                guard let letter = cut.letter, 0 < letter, letter < length else { continue }
                let at = taken.firstIndex { row.cuts[$0].sound > cut.sound } ?? taken.count
                let before = at > 0 ? row.cuts[taken[at - 1]] : nil, after = at < taken.count ? row.cuts[taken[at]] : nil
                guard letter > before?.letter ?? 0, letter < after?.letter ?? length,
                      cut.time - (before?.time ?? row.start) >= least, (after?.time ?? row.end) - cut.time >= least else { continue }
                taken.insert(i, at: at)
            }
        }
        let least = mode == .adaptive ? readable : shortest
        add("syllable", least)
        if mode != .syllable { add("sound", least) }
        return taken
    }

    /// The whole text in order, each part with its time. Silent letters and those of a missing sound stay with the part before them.
    static func segments(_ row: Row, _ mode: Mode) -> [Segment] {
        let text = Array(row.text), cuts = chosen(row, mode).map { row.cuts[$0] }, letters = [0] + cuts.map { $0.letter! } + [text.count], times = [row.start] + cuts.map(\.time) + [row.end]
        return (0...cuts.count).map { Segment(text: String(text[letters[$0]..<letters[$0 + 1]]), start: times[$0], end: times[$0 + 1]) }
    }

    // MARK: A recording

    func timeline(_ words: [Word], _ evidence: WordSoundsEvidence, language: String, said: [[(ipa: String, kind: String)]], phones: WordSoundsPhones? = nil) throws -> Timeline {
        let alignment = WordSoundsAlignment(model: model, evidence: evidence), hop = WordSoundsEvidence.hop, n = evidence.frames
        let rows = try words.indices.map { i -> Row in
            try Task.checkCancellation()
            let w = words[i]
            func neighbour(_ j: Int, _ gap: (Word) -> Double) -> WordSoundsFacts.Neighbour? {
                guard words.indices.contains(j), !said[j].isEmpty, abs(gap(words[j])) < 0.15 else { return nil }
                return (sounds: said[j], start: words[j].start, end: words[j].end)
            }
            let left = neighbour(i - 1) { w.start - $0.end }, right = neighbour(i + 1) { $0.start - w.end }
            return row(w, said[i], before: left?.sounds.last?.kind, after: right?.sounds.first?.kind, english: (w.language ?? language).lowercased().hasPrefix("en"), alignment,
                       phones: phones, left: left, right: right)
        }
        // Voice outside every word is reported without a name.
        let loud = PilotFeatures.percentile(evidence.level.map(Double.init).sorted(), 0.95) - 30
        var free = evidence.level.map { Double($0) > loud }
        for w in words {
            let a = max(0, Int(((w.start - 0.05) / hop - 1e-9).rounded(.up))), b = min(n, Int(((w.end + 0.05) / hop - 1e-9).rounded(.up)))
            if a < b { for i in a..<b { free[i] = false } }
        }
        func runs(_ on: [Bool], _ least: Double) -> [[Double]] {
            var out = [[Double]](), from: Int?
            func milli(_ i: Int) -> Double { (Double(i) * hop * 1000).rounded(.toNearestOrEven) / 1000 }
            for i in 0...on.count {
                let now = i < on.count && on[i]
                if now, from == nil { from = i }
                if !now, let a = from { if Double(i - a) * hop >= least { out.append([milli(a), milli(i)]) }; from = nil }
            }
            return out
        }
        func tenth(_ v: Double) -> Double { (v * 10).rounded(.toNearestOrEven) / 10 }
        let every = stride(from: 0, to: n, by: 2)
        return Timeline(method: model.method, words: rows, unnamed: runs(free, 0.08), voicing: runs(evidence.voiced.map { $0 > 0.5 }, 0.03),
                        track: Track(step: 2 * hop, pitchHz: every.map { tenth(Double(evidence.pitch[$0]) * 500) }, levelDB: every.map { tenth(Double(evidence.level[$0])) }))
    }

    /// Divided words on the recording's own sample clock.
    static func project(_ rows: [Row], rate: Int) -> [Shown] {
        func sample(_ t: Double) -> Int { Int((t * Double(rate)).rounded(.toNearestOrEven)) }
        return rows.compactMap { row in
            guard !row.locked else { return nil }
            let start = sample(row.start), end = sample(row.end)
            func parts(_ mode: Mode) -> [Part]? {
                let s = segments(row, mode)
                guard s.count > 1 else { return nil }
                return s.indices.map { Part(text: s[$0].text, startSample: $0 == 0 ? start : sample(s[$0].start), endSample: $0 + 1 == s.count ? end : sample(s[$0 + 1].start), startKind: $0 == 0 ? "published-word" : "observed-internal") }
            }
            let modes = ["adaptive": parts(.adaptive), "sound": parts(.sound), "syllable": parts(.syllable)].compactMapValues { $0 }
            guard !modes.isEmpty else { return nil }
            return Shown(text: row.text, startSample: start, endSample: end, presentation: modes)
        }
    }

    /// - phonemes: what the phoneme recogniser heard in the same recording.
    public func analyse(_ input: AcousticInput, wordFile: URL, language: String, espeak: URL, model file: URL, phonemes: AcousticEvidence) throws -> Timeline {
        let payload = try Data(contentsOf: wordFile)
        guard let words = try? JSONDecoder().decode([Word].self, from: payload), words.count <= 20_000,
              words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start && $0.text.count <= 256 }) else { throw Failure.words }
        let lane = input.vocalStem ?? input.audio, own = try AnalysisAudio.sampleRate(lane), rate = own == 44_100 ? own : 48_000
        let evidence = try WordSoundsEvidence.measure(AnalysisAudio.decode(lane, rate: rate), rate: rate, phonemes: phonemes, model: model)
        var said = [[(ipa: String, kind: String)]](repeating: [], count: words.count)
        for i in words.indices {
            guard let given = words[i].sounds else { continue }
            said[i] = try given.map { ipa in
                guard let kind = model.kind(ipa) else { throw Failure.words }
                return (ipa, kind)
            }
        }
        let languages = Set(words.filter { $0.sounds == nil }.map { $0.language ?? language })
        for spoken in languages {
            let mine = words.indices.filter { words[$0].sounds == nil && (words[$0].language ?? language) == spoken }, texts = mine.map { words[$0].text }
            // A language eSpeak does not have leaves its words whole.
            do { let known = try pronounce(texts, language: spoken.lowercased(), espeak: espeak); for i in mine { said[i] = known[words[i].text] ?? [] } }
            catch Failure.speech where languages.count > 1 { continue }
        }
        var timeline = try timeline(words, evidence, language: language, said: said, phones: model.performed.map { _ in WordSoundsPhones(phonemes, model: model) })
        let master = try AnalysisAudio.sampleRate(input.audio), audio = try CoreMLPhonemeModel.fileDigest(input.audio)
        timeline.projection = Projection(masterRate: master, audioSHA256: audio, laneSHA256: input.vocalStem == nil ? audio : try CoreMLPhonemeModel.fileDigest(lane),
                                         modelSHA256: try CoreMLPhonemeModel.fileDigest(file), wordInputSHA256: try CoreMLPhonemeModel.fileDigest(wordFile), words: Self.project(timeline.words, rate: master))
        return timeline
    }
}
#endif
