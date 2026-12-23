import Foundation
import Testing
@testable import ProtokeDirector
@testable import ProtokeStudio

/// The full comparison with Python is `scripts/words_oracle.py`.
@Suite struct PerformedWordsTests {
    private func word(_ text: String, _ start: Double, _ end: Double) -> Word { PyDict([("text", .str(text)), ("start", .float(start)), ("end", .float(end))]) }

    @Test func richTextKeepsOnlyWhatIsRead() {
        #expect(LyricSheet.plain(richText: Data(#"{\rtf1 it\uc0\u8217 s \u-10179 \u-8704 }"#.utf8)).trimmingCharacters(in: .whitespaces) == "it’s 😀")
        #expect(LyricSheet.plain(richText: Data(#"{\rtf1 it\u8217?s {\uc2 \u233\'e9xt} \u322l}"#.utf8)) == "it’s ét ł")
        #expect(LyricSheet.plain(richText: Data(#"{\rtf1{\fonttbl{\f0 Helvetica;}}Hello\par world}"#.utf8)) == "Hello\nworld")
    }

    @Test func writtenLinesTakeTheTimesOfWhatWasHeard() {
        let found = LyricAlignment.align([word("hello", 1, 1.4), word("word", 1.5, 2)], to: ["Hello, world"])
        #expect(found.lines.flatMap { $0 }.map(\.text) == ["Hello,", "world"])
        #expect(found.lines[0][0].start == 1 && found.written == 2 && found.matched >= 1)
    }

    @Test func overlappingVoicesKeepTheirMeasuredEnds() throws {
        let words = [word("held", 1, 3), word("counter", 1.5, 1.8), word("after", 3.1, 3.4)]
        let lines = try PerformedTiming.project(PyDict(), raw: words, baseline: words, duration: 4).lines.flatMap { $0 }
        #expect(lines.map(\.text) == ["held", "counter", "after"] && lines.map(\.end) == [3, 1.8, 3.4])
    }

    @Test func correctionsToTheEarlierTimelineSurvive() throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let words = [word("one", 1, 1.33), word("more", 1.3, 1.63)], path = place.appendingPathComponent("edits.json").path
        let old = try PerformedTiming.project(PyDict(), raw: words, baseline: words, duration: 3, version: 2).lines
        try TimingDraft(path: path, lines: PerformedTiming.value(old), duration: 3).save(1, [1.35, 1.6], revisit: true)
        #expect(try PerformedTiming.observed(path, raw: words, duration: 3)?.edits[1] == [1.35, 1.6])
    }
}
