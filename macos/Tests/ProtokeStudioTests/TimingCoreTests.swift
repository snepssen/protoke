import Foundation
import Testing
@testable import ProtokeDirector
@testable import ProtokeStudio

private func word(_ text: String, _ start: Double, _ end: Double, _ more: (String, PyValue)...) -> PyDict {
    PyDict([("text", .str(text)), ("start", .float(start)), ("end", .float(end))] + more)
}

/// The exhaustive comparison with Python is `scripts/song_oracle.py`. These keep the rules readable.
@Suite struct TimingCoreTests {
    private func folder() throws -> String {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-studio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.path
    }

    @Test func overlapsStayInPublishedTimingAndOnlyLeaveTheHighlight() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let words = [word("held", 0, 2), word("answer", 1, 1.5)]
        let draft = try TimingDraft(path: home + "/a.sync.json", lines: .list([.list(words.map(PyValue.dict))]), duration: 3)
        let published = try draft.resolved().words
        #expect(published[0].end == 2)
        let shown = try #require(Presentation.display(published))
        for (a, b) in zip(shown, shown.dropFirst()) { #expect(a.end <= b.start) }
        #expect(published[0].end == 2 && published[1].start == 1)
    }

    @Test func groupsByPauseWidthAndCount() {
        let words = [word("one", 0, 0.5), word("two", 0.6, 1), word("three", 3, 3.5)]
        #expect(LyricLayout.group(words, [0, 1, 2]) == [[0, 1], [2]])
        #expect(LyricLayout.group(words, [0, 1, 2], maxChars: 4) == [[0], [1], [2]])
        #expect(LyricLayout.group(words, [0, 1, 2], maxWords: 1) == [[0], [1], [2]])
    }

    @Test func wideCharactersMeasureWide() {
        #expect(LyricLayout.readingWidth("夜空") == 2.06)
        #expect(LyricLayout.readingWidth("e\u{301}") == LyricLayout.readingWidth("e"))
        #expect(!EastAsianWidth.isWide("ż") && EastAsianWidth.isWide("한"))
    }

    @Test func subtitleTimesAndTextAreSafe() {
        #expect(LyricSubtitles.time(3661.005) == "1:01:01.00")
        #expect(LyricSubtitles.time(-1) == "0:00:00.00")
        #expect(LyricSubtitles.escaped("{\\b1}") == "(/b1)")
        #expect(LyricSubtitles.colour("#1a2B3c") == "&H3C2B1A&")
    }

    @Test func aDocumentThatPointsOutsideItsFolderIsRefused() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let arrays = home + "/a.bin"
        try Data().write(to: URL(fileURLWithPath: arrays))
        func document(_ master: String, schema: String = "protoke.prepared-song/1") throws -> String {
            let text = """
            {"schema": "\(schema)", "arrays": "a.bin", "files": {"a.bin": {"bytes": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}},
             "song": {"duration": 1.0}, "media": {"master": \(master)}, "settings": {}, "analysis": {}, "timing": {}, "acoustic": {}, "music": {}, "direction": {}, "stages": []}
            """
            try Data(text.utf8).write(to: URL(fileURLWithPath: home + "/Song.json"))
            return home + "/Song.json"
        }
        #expect(throws: PreparedState.Unsupported.self) { try PreparedState(document("{\"$file\": \"../x.wav\"}")) }
        #expect(throws: PreparedState.Unsupported.self) { try PreparedState(document("{\"$path\": \"/x.wav\"}"), assets: [:], song: "/x.wav") }
        #expect(throws: PreparedState.Unsupported.self) { try PreparedState(document("{\"$path\": \"/x.wav\"}", schema: "protoke.prepared-song/9")) }
        #expect(try PreparedState(document("{\"$path\": \"/x.wav\"}")).audio == "/x.wav")
        try Data("x".utf8).write(to: URL(fileURLWithPath: arrays))
        #expect(throws: PreparedState.Unsupported.self) { try PreparedState(home + "/Song.json") }
    }

    /// The next word may cut a word short after its parts were chosen. A last part too short to see joins the one before it.
    @Test func soundTimingLeavesNoPartTooShortToSee() throws {
        func part(_ text: String, _ a: Int, _ b: Int) -> PyValue {
            .dict(PyDict([("text", .str(text)), ("startSample", .int(a)), ("endSample", .int(b)), ("startKind", .str(a == 96000 ? "published-word" : "observed-internal"))]))
        }
        func shown(_ end: Double, _ mode: String, schema: String = Presentation.soundTiming) throws -> [String] {
            let parts: [PyValue] = [part("f", 96000, 100800), part("a", 100800, 112800), part("ce", 112800, 120000)]
            let entry = PyDict([("text", "face"), ("startSample", .int(96000)), ("endSample", .int(120000)), ("presentation", .dict(PyDict([(mode, .list(parts))])))])
            let projection = PyDict([("schema", .str(schema)), ("masterRate", .int(48000)), ("words", .list([.dict(entry)]))])
            let word = Word([("text", "face"), ("start", .float(2)), ("end", .float(2.5)), ("timing_reliable", .bool(true))]), seen = word.with(("end", .float(end)))
            let snapshot = Presentation.shown(projection, published: [word], displayed: [seen])
            return Presentation.pilot([seen], snapshot, mode: mode)[0]["karaokeUnits"]?.listValue?.compactMap { $0["active"]?.string } ?? []
        }
        #expect(try shown(2.4, "sound") == ["f", "a", "ce"])
        #expect(try shown(2.37, "sound") == ["f", "ace"])
        #expect(try shown(2.4, "adaptive") == ["f", "ace"])
        #expect(try shown(2.01, "sound") == [])
        #expect(try shown(2.37, "sound", schema: "protoke.acoustic-projection/1") == ["f", "a", "ce"])          // the pilot's are left as they were
    }

    #if canImport(NaturalLanguage)
    /// Sound timing reads every word as English, so words that may be another language are asked about without sounds.
    @Test func wordsInAnotherLanguageStayWhole() {
        let english = "we walked along the river until the lights came on and nobody said a word about tomorrow".split(separator: " ").map(String.init)
        let polish = "nad rzeką szliśmy razem aż do rana i nikt nie mówił o tym co będzie jutro".split(separator: " ").map(String.init)
        func asked(_ words: [String], language: String = "en-US") -> [Bool] {
            let answer = WordSoundsRun.asked(words.map { PyDict([("text", .str($0)), ("language", .str(language))]) })
            #expect(answer.notEnglish == answer.words.count { $0["sounds"] != nil } && answer.words.map { $0.text("text") } == words)
            return answer.words.map { $0["sounds"] == nil }
        }
        #expect(asked(english).allSatisfy { $0 })
        #expect(asked(polish).allSatisfy { !$0 })
        let mixed = asked(english + polish + english)
        #expect(mixed[english.count..<english.count + polish.count].allSatisfy { !$0 })
        #expect(mixed.prefix(english.count - 4).allSatisfy { $0 } && mixed.suffix(english.count - 4).allSatisfy { $0 })
        #expect(asked(english, language: "pl").allSatisfy { !$0 })
        #expect(asked(["we", "met", "at", "the", "café", "by", "the", "river"])[4] == false)
        #expect(asked([]).isEmpty)
    }
    #endif
}
