import Testing
@testable import ProtokePerformance

@Test func sequenceMatcherMatchesDifflib() {
    // values from Python difflib.SequenceMatcher(None, a, b, autojunk=False).ratio()
    #expect(abs(SequenceMatcher.ratio("abcd", "bcde") - 0.75) < 1e-12)
    #expect(abs(SequenceMatcher.ratio("zarząd", "zarżom") - 0.5) < 1e-12)
    #expect(SequenceMatcher.ratio("", "") == 1)
    #expect(SequenceMatcher.ratio("abc", "") == 0)
}

@Test func repetitionGroupsKeepTimings() {
    let words = ["lap", "lap", "lap", "around", "the", "sun"].enumerated().map {
        TimedWord(text: $1, start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25, timing: .asr, source: "vocals")
    }
    let groups = PerformanceFusion.repetitions(words, gap: 0.6)
    #expect(groups.count == 1)
    #expect(groups[0].count == 3)
    #expect(groups[0].kind == "recognised-repetition")
}

@Test func greedyDecodeCollapsesRepeatsAndSplitsOnSeparator() {
    // labels: blank, |, a, b
    let labels: [String?] = ["<blank>", "|", "a", "b"]
    func row(_ k: Int) -> [Float] { (0..<4).map { $0 == k ? 0 : -9 } }
    let path = [2, 2, 0, 2, 1, 3, 3, 1]
    let p = CharacterPosteriors(logProbs: path.flatMap(row), frames: path.count, labels: labels, blank: 0, separator: 1, origin: 0, hop: 0.02)
    let words = p.greedyWords()
    #expect(words.map(\.text) == ["aa", "b"])
    #expect(abs(words[1].start - 0.10) < 1e-9)
}

@Test func supportPrefersTheSpokenSpelling() {
    let labels: [String?] = ["<blank>", "|", "a", "b"]
    func row(_ k: Int) -> [Float] { (0..<4).map { $0 == k ? -0.05 : -4 } }
    let path = [0, 2, 2, 0, 3, 0]
    let p = CharacterPosteriors(logProbs: path.flatMap(row), frames: path.count, labels: labels, blank: 0, separator: 1, origin: 0, hop: 0.02)
    let right = p.support(0..<6, sequence: [2, 3])!, wrong = p.support(0..<6, sequence: [3, 2])!
    #expect(right > wrong)
}
