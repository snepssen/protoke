import Foundation
import Testing
@testable import ProtokePhonetics

private func example() throws -> (LyricSource, [PronouncedWord]) {
    let source = LyricSource("🌒 Tssssssssss!\r\nDon't phew — pheeeeeeeeeewww.")
    let words = source.words
    let overrides = [
        words[0].id: PronunciationOverride(variants: [Pronunciation(syllables: [
            ExpectedSyllable(phones: [ExpectedPhone("s", display: [words[0].range])])
        ], event: .sibilance)]),
        words[1].id: PronunciationOverride(variants: [Pronunciation(syllables: [
            ExpectedSyllable(phones: [ExpectedPhone("a")], nucleus: 0)
        ])]),
        words[2].id: PronunciationOverride(variants: [Pronunciation(syllables: [
            ExpectedSyllable(phones: [ExpectedPhone("a")], nucleus: 0)
        ])]),
        words[3].id: PronunciationOverride(variants: [Pronunciation(syllables: [
            ExpectedSyllable(phones: [ExpectedPhone("missing"), ExpectedPhone("s")])
        ], event: .glide)]),
    ]
    return (source, try preparePronunciations(for: source, language: "en", overrides: overrides))
}

private func evidence(_ frames: [Int], kind: AcousticModelIdentity.TokenKind = .phoneme) -> AcousticEvidence {
    let labels = ["<blank>", "s", "a", "ɸ"]
    return AcousticEvidence(model: AcousticModelIdentity(id: "fixture", revision: "1", license: "MIT", tokenKind: kind),
                            sampleRate: 1000, sampleCount: Int64(frames.count * 10), firstFrameSample: 0, frameHop: 10,
                            labels: labels, blankIndex: 0, logProbabilities: frames.flatMap { best in
        labels.indices.map { $0 == best ? -0.003 : -7.0 }
    })
}

@Test func exactUnicodeSourceAndMappingsRoundTrip() throws {
    let (source, words) = try example()
    #expect(source.words.map(\.text) == ["Tssssssssss", "Don't", "phew", "pheeeeeeeeeewww"])
    let raw = source.text as NSString
    for word in source.words {
        #expect(raw.substring(with: NSRange(location: word.range.start, length: word.range.length)) == word.text)
    }
    #expect(words[0].variants[0].syllables[0].phones[0].display == [source.words[0].range])
    #expect(try JSONDecoder().decode(LyricSource.self, from: JSONEncoder().encode(source)) == source)
}

@Test func coarsePassRecoversDisplacementAndPreservesLocksAndUnassignedEvidence() throws {
    let (source, words) = try example()
    let audio = evidence([0, 1, 1, 3, 3, 0] + [Int](repeating: 0, count: 1100) + [2, 2, 0, 2, 2, 1, 1])
    let lock = SampleSpan(start: 11_090, end: 11_110)
    let report = try SequenceAligner().align(lyrics: source, pronunciations: words, evidence: audio,
                                              anchors: [words[1].id: TimingAnchor(sample: 60, weight: 1)],
                                              locks: [words[2].id: lock])
    let result = report.lines.flatMap(\.words)
    #expect(result[0].span == SampleSpan(start: 10, end: 30))
    #expect(result[1].span == SampleSpan(start: 11_060, end: 11_080))
    #expect(result[1].review.contains(.disagreesWithASR))
    #expect(result[2].lockedSpan == lock)
    let nucleus = try #require(result[2].syllables[0].nucleusSpan)
    #expect(nucleus.start >= lock.start && nucleus.end <= lock.end)
    #expect(result[3].review.contains(.unsupportedPhone))
    #expect(result[3].span == SampleSpan(start: 11_110, end: 11_130))
    #expect(report.unassigned == [UnassignedVocalEvidence(span: SampleSpan(start: 30, end: 50), label: "ɸ", event: .unknown)])
    #expect(try PhoneticAlignment.read(JSONEncoder().encode(report)) == report)
}

@Test func repeatedPhoneRequiresSeparationAndMissingPhonesStayUnresolved() throws {
    let text = LyricSource("a a")
    let variants = [Pronunciation(syllables: [ExpectedSyllable(phones: [ExpectedPhone("a")])])]
    let overrides = Dictionary(uniqueKeysWithValues: text.words.map { ($0.id, PronunciationOverride(variants: variants)) })
    let words = try preparePronunciations(for: text, language: "en", overrides: overrides)
    let report = try SequenceAligner().align(lyrics: text, pronunciations: words, evidence: evidence([2, 2]))
    #expect(report.summary.alignedPhones == 1)
    #expect(report.lines[0].words.contains { $0.review.contains(.missingPhone) })
}

@Test func invalidLockAndCharacterCTCAreRejected() throws {
    let (source, words) = try example()
    #expect(throws: PhoneticError.self) {
        try SequenceAligner().align(lyrics: source, pronunciations: words, evidence: evidence([0, 1], kind: .grapheme))
    }
    #expect(throws: PhoneticError.self) {
        try SequenceAligner().align(lyrics: source, pronunciations: words, evidence: evidence([0, 1]),
                                     locks: [words[0].id: SampleSpan(start: 10, end: 30)])
    }
    #expect(throws: PhoneticError.self) {
        try PhoneticAlignment.read(Data(#"{"version":2}"#.utf8))
    }
}

@Test func syntheticOnsetAndOffsetDisplacements() throws {
    let source = LyricSource("sings")
    let word = try #require(source.words.first)
    let variant = Pronunciation(syllables: [ExpectedSyllable(phones: [ExpectedPhone("s")])])
    let phones = try preparePronunciations(for: source, language: "en", overrides: [
        word.id: PronunciationOverride(variants: [variant])
    ])
    var frames = [Int](repeating: 0, count: 2500)
    frames[1200...1210] = ArraySlice(repeating: 1, count: 11)
    let posterior = evidence(frames)
    let reference = [word.id: SampleSpan(start: 12_000, end: 12_110)]
    for error in [20, 50, 100, 500, 2000, 11_000] {
        for sign in [-1, 1] {
            let start = 12_000 + Int64(error * sign)
            let baseline = [word.id: SampleSpan(start: start, end: start + 110)]
            let report = try SequenceAligner().align(lyrics: source, pronunciations: phones, evidence: posterior,
                anchors: [word.id: TimingAnchor(sample: start, weight: 1)])
            let comparison = try BoundaryBenchmark.compare(report, reference: reference, baseline: baseline, level: .word)
            #expect(comparison.baseline?.onset?.medianMilliseconds == Double(error))
            #expect(comparison.acoustic.onset?.medianMilliseconds == 0)
            #expect(comparison.acoustic.offset?.medianMilliseconds == 0)
        }
    }
}

@Test func spectralRefinementKeepsCoarseEvidenceAndRespectsLocks() throws {
    let source = LyricSource("sss sss")
    let words = source.words
    let pronunciation = Pronunciation(syllables: [ExpectedSyllable(phones: [ExpectedPhone("s")])], event: .sibilance)
    let entries = Dictionary(uniqueKeysWithValues: words.map { ($0.id, PronunciationOverride(variants: [pronunciation])) })
    let phones = try preparePronunciations(for: source, language: "en", overrides: entries)
    var frames = [Int](repeating: 0, count: 50)
    frames[20..<27] = ArraySlice(repeating: 1, count: 7)
    frames[35..<40] = ArraySlice(repeating: 1, count: 5)
    let lock = SampleSpan(start: 350, end: 400)
    let coarse = try SequenceAligner().align(lyrics: source, pronunciations: phones, evidence: evidence(frames),
                                             locks: [words[1].id: lock])
    let features = (0..<100).map { frame in
        let active = (28..<57).contains(frame) || (69..<81).contains(frame)
        return SpectralFeatures(rms: active ? 0.02 : 0, flux: frame == 28 || frame == 57 ? 0.8 : 0,
                                highFrequencyRatio: active ? 0.7 : 0)
    }
    let refined = try BoundaryRefiner().refine(coarse, features: features, hop: 5)
    let first = refined.lines[0].words[0].syllables[0].phones[0]
    #expect(first.coarseSpan == SampleSpan(start: 200, end: 270))
    #expect(first.span?.start == 140)
    #expect(first.span?.end == 285)
    #expect(first.spectralHopSamples == 5)
    #expect(refined.lines[0].words[1] == coarse.lines[0].words[1])
    #expect(try PhoneticAlignment.read(JSONEncoder().encode(refined)) == refined)
}

@Test func cancelledDecoderReleasesTheRun() async throws {
    let (source, words) = try example()
    let job = Task {
        try SequenceAligner().align(lyrics: source, pronunciations: words,
                                     evidence: evidence([Int](repeating: 0, count: 2000))) { fraction in
            if fraction == 0 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
}
