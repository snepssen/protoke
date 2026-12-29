#if canImport(Accelerate)
import Foundation
import Testing
@testable import ProtokeAcoustics

/// The timing inside words. Parity with the Python reference on recordings is `research/e47/parity47.py`; these need no model.
struct WordSoundsTests {
    private static let states = ["ah", "l", "w", "n", "s", "f", "h", "dh", "t", "ch", "quiet"]

    private func model(limit: Double = 0.4) -> WordSoundsModel {
        let reader = WordSoundsModel.Reader(mean: [], scale: [], weights: [], bias: [])
        let length = Dictionary(uniqueKeysWithValues: Self.states.dropLast().map { ($0, WordSoundsModel.Length(log: -2.5, stretch: 1, sd: 0.4)) })
        let trust = WordSoundsModel.Trust(weights: [0, 1, 0, 0, 0, 0], limit: limit)
        return WordSoundsModel(schema: WordSoundsModel.schemas[0], method: "test", states: Self.states, kinds: ["s": "s", "o": "ah", "a": "ah", "n": "n", "m": "n", "t": "t"],
                               families: Dictionary(uniqueKeysWithValues: Self.states.dropLast().map { ($0, "x") }), network: .init(mean: [], scale: [], layers: [], outputs: 0),
                               sound: reader, edge: reader, lengths: length, settings: .init(sound: 0.5, edge: 0.5, loose: 0.02, length: 0.25, skip: 5),
                               trust: ["syllable": trust, "sound": trust], spelling: ["s": "s", "o": "oʊ", "n": "n", "e": "", "a": "ə"])
    }

    /// Clear evidence: quiet, then each kind for its time, then quiet.
    private func evidence(_ parts: [(String, Double)]) -> WordSoundsEvidence {
        var sounds = [Double](), edges = [Double](), last = ""
        for (kind, seconds) in parts {
            for i in 0..<Int((seconds / 0.005).rounded()) {
                sounds += Self.states.map { $0 == kind ? -0.05 : -5 }
                edges.append(i == 0 && kind != last ? 4 : -4)
            }
            last = kind
        }
        return WordSoundsEvidence(sounds: sounds, edges: edges, states: Self.states.count)
    }

    @Test func aWordIsDividedWhereItsSoundsChange() throws {
        let sounds = WordSounds(model()), found = evidence([("quiet", 0.3), ("s", 0.1), ("ah", 0.2), ("quiet", 0.3)])
        let row = sounds.row(.init(text: "so", start: 0.31, end: 0.6), [("s", "s"), ("oʊ", "ah")], before: nil, after: nil, english: true, .init(model: sounds.model, evidence: found))
        #expect(row.segments.map(\.text) == ["s", "o"] && row.start == 0.31 && row.end == 0.6)
        #expect(abs(row.segments[1].start - 0.4) < 0.011 && row.segments[0].end == row.segments[1].start && row.segments.last?.end == 0.6)
        #expect(row.cuts.first?.origin == "measured" && row.display == "sound")
        // The recording's own samples join exactly, and a locked word is left out.
        let shown = WordSounds.project([row], rate: 44_100), parts = try #require(shown.first?.presentation["adaptive"])
        #expect(parts[0].startSample == 13_671 && parts[0].endSample == parts[1].startSample && parts[1].endSample == 26_460)
        #expect(parts.map(\.startKind) == ["published-word", "observed-internal"])
        let locked = sounds.row(.init(text: "so", start: 0.31, end: 0.6, locked: true), [("s", "s"), ("oʊ", "ah")], before: nil, after: nil, english: true, .init(model: sounds.model, evidence: found))
        #expect(WordSounds.project([locked], rate: 44_100).isEmpty)
    }

    @Test func doubtLeavesTheWordWhole() {
        let sounds = WordSounds(model(limit: 0.9999)), found = evidence([("quiet", 0.3), ("s", 0.1), ("ah", 0.2), ("quiet", 0.3)])
        let row = sounds.row(.init(text: "so", start: 0.3, end: 0.6), [("s", "s"), ("oʊ", "ah")], before: nil, after: nil, english: true, .init(model: sounds.model, evidence: found))
        #expect(row.display == "word" && row.segments.count == 1 && row.cuts.count == 1 && !row.cuts[0].used)
        // Without letters to show, nothing is shown either, but what was heard is kept.
        let foreign = WordSounds(model()).row(.init(text: "so", start: 0.3, end: 0.6), [("s", "s"), ("oʊ", "ah")], before: nil, after: nil, english: false, .init(model: sounds.model, evidence: found))
        #expect(foreign.display == "word" && foreign.sounds.count == 2 && foreign.cuts[0].letter == nil)
        // Too short to hold its sounds.
        #expect(sounds.row(.init(text: "so", start: 0.3, end: 0.32), [("s", "s"), ("oʊ", "ah")], before: nil, after: nil, english: true, .init(model: sounds.model, evidence: found)).sounds.isEmpty)
    }

    @Test func syllablesTakeTheConsonantsThatCanStartThem() {
        // mel·o·dy, ex·tra: s + t start the last syllable.
        #expect(WordSounds.levels(["n", "ah", "l", "ah", "t", "ah"]).map(\.syllable) == [false, true, false, true, false])
        #expect(WordSounds.levels(["ah", "t", "s", "t", "l", "ah"]).map(\.syllable) == [false, true, false, false, false])
        #expect(WordSounds.levels(["ah", "n", "t", "ah"]).map(\.syllable) == [false, true, false])
        #expect(WordSounds.levels(["ah", "ah"]).map { [$0.syllable, $0.sound] } == [[true, false]])
    }

    private func row(_ text: String, _ cuts: [(sound: Int, level: String, time: Double, letter: Int)], end: Double = 1) -> WordSounds.Row {
        var row = WordSounds.Row(text: text, start: 0, end: end, locked: false)
        row.cuts = cuts.map { .init(sound: $0.sound, level: $0.level, time: $0.time, confidence: 0.9, origin: "measured", letter: $0.letter, sure: true, used: false) }
        return row
    }

    @Test func aSoundNeverCostsASyllable() {
        // The sound cut at 0.50 is too close to the syllable at 0.52: the syllable stays.
        let row = row("melody", [(1, "sound", 0.2, 1), (2, "sound", 0.5, 2), (3, "syllable", 0.52, 3), (4, "syllable", 0.8, 4)])
        #expect(WordSounds.chosen(row, .syllable) == [2, 3] && WordSounds.chosen(row, .sound) == [0, 2, 3])
        #expect(WordSounds.segments(row, .sound).map(\.text) == ["m", "el", "o", "dy"])
    }

    @Test func adaptiveDividesOnlyWhatCanBeRead() {
        // 40 ms is drawn when sounds are asked for, but is too short to be a step of its own.
        let row = row("so", [(1, "sound", 0.04, 1)])
        #expect(WordSounds.chosen(row, .sound) == [0] && WordSounds.chosen(row, .adaptive).isEmpty)
        let shown = WordSounds.project([row], rate: 44_100).first
        #expect(shown?.presentation["sound"]?.count == 2 && shown?.presentation["adaptive"] == nil && shown?.presentation["syllable"] == nil)
        #expect(WordSounds.chosen(self.row("so", [(1, "sound", 0.02, 1)]), .sound).isEmpty)
        let hasty = self.row("ago", [(1, "syllable", 0.05, 1)])
        #expect(WordSounds.chosen(hasty, .syllable) == [0] && WordSounds.chosen(hasty, .adaptive).isEmpty)
    }

    @Test func lettersKeepTheirOrderAndNumbersStayWhole() {
        let row = row("abc", [(1, "sound", 0.3, 2), (2, "sound", 0.6, 1)])
        #expect(WordSounds.segments(row, .sound).map(\.text) == ["ab", "c"])
        #expect(WordSoundsSpelling.letters("1999", ["n", "aɪ", "n"], rules: [:]).isEmpty)
    }

    @Test func aCutSaysHowItWasFound() {
        var edges = [Double](repeating: -1, count: 100)
        edges[52] = 1
        #expect(WordSounds.origin(0.25, 0.9, edges) == "measured" && WordSounds.origin(0.1, 0.9, edges) == "inferred")
        #expect(WordSounds.origin(0.25, 0.2, edges) == "interpolated")
    }
}
#endif
