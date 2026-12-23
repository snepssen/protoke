import Foundation
import Testing
@testable import ProtokePhonetics

private func posterior(_ observed: [Int]) -> AcousticEvidence {
    let labels = ["<blank>", "s", "a", "m", "u", "b", "e", "f", "k"]
    return AcousticEvidence(model: AcousticModelIdentity(id: "fixture", revision: "1", license: "MIT", tokenKind: .phoneme),
                            sampleRate: 1000, sampleCount: Int64(observed.count * 10), firstFrameSample: 0,
                            frameHop: 10, labels: labels, blankIndex: 0, logProbabilities: observed.flatMap { best in
        labels.indices.map { $0 == best ? -0.01 : -8 }
    })
}

private func pronunciation(_ symbols: String) -> Pronunciation {
    Pronunciation(syllables: [ExpectedSyllable(phones: symbols.map { ExpectedPhone(String($0)) })])
}

private struct ExtraPhonemizer: Phonemizer {
    func pronounce(_ word: LyricSource.Word, language: String) throws -> [Pronunciation] { [pronunciation("fak")] }
}

@Test func regionalSearchKeepsAWholeLaterPhraseEvenWhenItRepeats() throws {
    let source = LyricSource("sa mu")
    let ids = source.words.map(\.id)
    let pronunciations = try preparePronunciations(for: source, language: "en", overrides: [
        ids[0]: PronunciationOverride(variants: [pronunciation("sa")]),
        ids[1]: PronunciationOverride(variants: [pronunciation("mu")]),
    ])
    var heard = [Int](repeating: 0, count: 1700)
    heard[10...15] = [1, 2, 0, 0, 3, 4]
    heard[1350...1355] = [1, 2, 0, 0, 3, 4]
    let anchors = [ids[0]: TimingAnchor(sample: 13_500, weight: 0.6, endSample: 13_520),
                   ids[1]: TimingAnchor(sample: 13_540, weight: 0.6, endSample: 13_560)]
    let report = try PerformanceAligner().align(lyrics: source, pronunciations: pronunciations,
                                                 evidence: posterior(heard), anchors: anchors)
    let layer = try #require(report.performance)
    #expect(layer.words.map(\.proposed?.span.start) == [13_500, 13_540])
    #expect(layer.words.map(\.accepted?.span.start) == [13_500, 13_540])
    #expect(layer.words.allSatisfy { $0.anchorCorroborated })
    #expect(try PhoneticAlignment.read(JSONEncoder().encode(report)) == report)
}

@Test func aWrongAnchorWithoutLocalSupportStaysSoftAndManualLocksStayExact() throws {
    let source = LyricSource("sa mu")
    let ids = source.words.map(\.id)
    let pronunciations = try preparePronunciations(for: source, language: "en", overrides: [
        ids[0]: PronunciationOverride(variants: [pronunciation("sa")]),
        ids[1]: PronunciationOverride(variants: [pronunciation("mu")]),
    ])
    var heard = [Int](repeating: 0, count: 1400)
    heard[120...125] = [1, 2, 0, 0, 3, 4]
    let lock = SampleSpan(start: 1240, end: 1270)
    let report = try PerformanceAligner().align(
        lyrics: source, pronunciations: pronunciations, evidence: posterior(heard),
        anchors: [ids[0]: TimingAnchor(sample: 12_500, weight: 1, endSample: 12_600)], locks: [ids[1]: lock])
    let layer = try #require(report.performance)
    #expect(layer.words[0].proposed?.span.start == 1200)
    #expect(layer.words[0].accepted == nil)
    #expect(!layer.words[0].anchorCorroborated)
    #expect(layer.words[1].accepted?.path == .manual)
    #expect(layer.words[1].accepted?.span == lock)
}

@Test func alternativesAndAddedVoicesHaveSeparateSourceMappings() throws {
    let source = LyricSource("sa missing mu")
    let ids = source.words.map(\.id)
    let pronunciation = try preparePronunciations(for: source, language: "en", overrides: [
        ids[0]: PronunciationOverride(variants: [pronunciation("be"), pronunciation("sa")]),
        ids[1]: PronunciationOverride(variants: [pronunciation("eee")]),
        ids[2]: PronunciationOverride(variants: [pronunciation("mu")]),
    ])
    let observed = [ObservedTranscriptWord(text: "extra", span: SampleSpan(start: 50, end: 80))]
    let evidence = posterior([0, 1, 2, 0, 0, 7, 2, 8, 0, 0, 3, 4, 0])
    let report = try PerformanceAligner().align(
        lyrics: source, pronunciations: pronunciation, evidence: evidence,
        anchors: [ids[0]: TimingAnchor(sample: 10, weight: 0.6, endSample: 30),
                  ids[2]: TimingAnchor(sample: 100, weight: 0.6, endSample: 120)],
        transcript: observed, phonemizer: ExtraPhonemizer())
    let layer = try #require(report.performance)
    #expect(layer.words[0].proposed?.pronunciationIndex == 1)
    #expect(layer.words[1].status == .omissionCandidate)
    #expect(layer.words[1].proposed == nil)
    let extra = try #require(layer.events.first { $0.kind == .added })
    #expect(extra.sourceWordIDs.isEmpty)
    #expect(extra.span == observed[0].span)
    let curated = try report.curatingPerformance([extra.id])
    #expect(curated.lyrics.text == "sa missing mu")
    #expect(curated.performanceCues(.curated).map(\.occurrenceID) == [extra.id])
    #expect(curated.performanceCues(.written).allSatisfy { $0.text != "extra" })
}

@Test func waveformDistinguishesStrongCopyAndLowGainEchoCandidate() throws {
    let rate = 8000
    var buffer = [Float](repeating: 0, count: 8000)
    var state: UInt32 = 23
    let fragment = (0..<420).map { _ in
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float(state % 1000) / 4000 - 0.125
    }
    for (offset, gain): (Int, Float) in [(400, 1), (1020, 0.80), (2600, 0.22)] {
        buffer.replaceSubrange(offset..<(offset + fragment.count), with: fragment.map { $0 * gain })
    }
    let waveform = PerformanceWaveform(samples: buffer, sampleRate: rate)
    let matches = try waveform.matches(seed: SampleSpan(start: 400, end: 820),
                                        in: SampleSpan(start: 900, end: 3100), clock: rate)
    #expect(matches.count == 2)
    #expect(matches.contains { $0.span.start == 1020 && $0.gain > 0.38 })
    #expect(matches.contains { $0.span.start == 2600 && $0.gain < 0.38 })
}

@Test func selectiveSpectralPassKeepsPerformanceAndRecordsSustainAsAProposal() throws {
    let source = LyricSource("a")
    let id = try #require(source.words.first?.id)
    let variants = try preparePronunciations(for: source, language: "en", overrides: [
        id: PronunciationOverride(variants: [pronunciation("a")])
    ])
    var observed = [Int](repeating: 0, count: 150)
    observed[30...33] = ArraySlice(repeating: 2, count: 4)
    let coarse = try PerformanceAligner().align(lyrics: source, pronunciations: variants, evidence: posterior(observed))
    let frames = (0..<300).map { i in
        SpectralFeatures(rms: (55..<175).contains(i) ? 0.02 : 0, flux: 0, highFrequencyRatio: 0.03, centroidHz: 500)
    }
    let refined = try BoundaryRefiner().refine(coarse, features: frames, hop: 5, policy: .selective)
    let phone = try #require(refined.lines.first?.words.first?.syllables.first?.phones.first)
    #expect(refined.performance?.events == coarse.performance?.events)
    #expect(refined.performance?.words.map(\.accepted) == coarse.performance?.words.map(\.accepted))
    let assessment = try #require(phone.boundaryAssessment)
    #expect(assessment.offset.reason == .sustainedBodyCandidate)
    #expect(assessment.offset.proposed == 870)
    #expect(assessment.offset.selected == 340)
}

@Test func enhancementKeepsASRAndManualDecisionsWhileCorrectingOneBoundary() throws {
    let source = LyricSource("sa mu be")
    let ids = source.words.map(\.id)
    let spoken = try preparePronunciations(for: source, language: "en", overrides:
        Dictionary(uniqueKeysWithValues: zip(ids, ["sa", "mu", "be"]).map {
            ($0.0, PronunciationOverride(variants: [pronunciation($0.1)]))
        }))
    var heard = [Int](repeating: 0, count: 160)
    heard.replaceSubrange(31..<37, with: [1, 1, 1, 2, 2, 2])
    heard.replaceSubrange(46..<54, with: [3, 3, 3, 3, 4, 4, 4, 4])
    heard.replaceSubrange(67..<75, with: [5, 5, 5, 5, 6, 6, 6, 6])
    let original = SampleSpan(start: 340, end: 375)
    let verified = SampleSpan(start: 465, end: 550)
    let report = try PerformanceAligner().align(lyrics: source, pronunciations: spoken, evidence: posterior(heard), anchors: [
        ids[0]: TimingAnchor(sample: original.start, weight: 0.6, endSample: original.end),
        ids[1]: TimingAnchor(sample: verified.start, weight: 0.6, endSample: verified.end),
        ids[2]: TimingAnchor(sample: 670, weight: 0.6, endSample: 750)
    ])
    let enhanced = try TimingEnhancer().enhance(report, baseline: [
        ids[1]: BaselineWordTiming(span: verified, status: .manuallyVerified),
        ids[2]: BaselineWordTiming(span: nil, status: .deliberatelyUntimed)
    ])
    let overlay = try #require(enhanced.enhancement)
    #expect(overlay.words[0].baseline?.span == original)
    #expect(overlay.words[0].onset?.sample == 310)
    #expect(overlay.words[0].offset?.provenance == .preservedASR)
    #expect(overlay.words[1].span == verified)
    #expect(overlay.words[1].onset?.provenance == .manuallyVerified)
    #expect(overlay.words[2].span == nil)
    let approved = try enhanced.approvingEnhancement([ids[0]: .init(onset: true, offset: false)])
    #expect(try PhoneticAlignment.read(JSONEncoder().encode(approved)) == approved)
    #expect(throws: PhoneticError.self) {
        try enhanced.approvingEnhancement([ids[1]: .init(onset: true, offset: true)])
    }
}

@Test func enhancementRetainsAnUncorroboratedBaselineAndOffersLargeRelocationForReview() throws {
    let source = LyricSource("sa")
    let id = try #require(source.words.first?.id)
    let spoken = try preparePronunciations(for: source, language: "en", overrides: [
        id: PronunciationOverride(variants: [pronunciation("sa")])
    ])
    var heard = [Int](repeating: 0, count: 1500)
    heard[123...126] = [1, 1, 2, 2]
    let report = try PerformanceAligner().align(lyrics: source, pronunciations: spoken, evidence: posterior(heard),
        anchors: [id: .init(sample: 12_500, weight: 0.6, endSample: 12_600)], improvedDisplacement: true)
    let output = try TimingEnhancer().enhance(report)
    let word = try #require(output.enhancement?.words.first)
    #expect(word.span == SampleSpan(start: 12_500, end: 12_600))
    #expect(word.alternative?.start == 1230)
    #expect(word.review == .relocation)
    #expect(!word.changedOffset && !word.changedOnset)
}

@Test func independentPhraseSearchFindsAnExtraLineOccupiedByThePrimaryPath() throws {
    let source = LyricSource("sa mu be fak")
    let ids = source.words.map(\.id)
    let pronunciations = try preparePronunciations(for: source, language: "en", overrides:
        Dictionary(uniqueKeysWithValues: zip(ids, ["sa", "mu", "be", "fak"]).map {
            ($0.0, PronunciationOverride(variants: [pronunciation($0.1)]))
        }))
    var heard = [Int](repeating: 0, count: 1800)
    let phrase = [1, 2, 0, 0, 0, 3, 4, 0, 0, 0, 5, 6, 0, 0, 0, 7, 2, 8, 0, 0]
    heard.replaceSubrange(40..<60, with: phrase)
    heard.replaceSubrange(1500..<1520, with: phrase)
    let tokens = ["sa", "mu", "be", "fak"]
    var obs = [ObservedTranscriptWord]()
    for start in [400, 15_000] {
        for (index, text) in tokens.enumerated() {
            let onset = Int64(start + index * 50)
            obs.append(ObservedTranscriptWord(text: text, span: SampleSpan(start: onset, end: onset + 35)))
        }
    }
    let anchors = Dictionary(uniqueKeysWithValues: zip(ids, obs.suffix(4)).map {
        ($0.0, TimingAnchor(sample: $0.1.span.start, weight: 0.6, endSample: $0.1.span.end))
    })
    let report = try PerformanceAligner().align(lyrics: source, pronunciations: pronunciations, evidence: posterior(heard),
        anchors: anchors, transcript: obs, improvedDisplacement: true, repeatSearch: .transcript)
    let layer = try #require(report.performance)
    #expect(layer.words[0].proposed?.span.start == 15_000)
    let repeatEvent = try #require(layer.events.first { $0.kind == .repeated && $0.unit == .phrase })
    #expect(repeatEvent.span.start == 15_000)
    #expect(repeatEvent.sourceWordIDs == ids)
}

@Test func abruptReleaseAndVoicedContinuityUseIndependentWaveformEvidence() {
    let rate = 8000
    let vowel = (0..<800).map { Float(sin(Double($0) * 2 * .pi / 40)) * 0.3 }
    let silence = [Float](repeating: 0, count: 800)
    let waveform = PerformanceWaveform(samples: silence + vowel + silence, sampleRate: rate)
    #expect(waveform.hasAbruptRelease(near: SampleSpan(start: 1000, end: 1450), clock: rate))
    #expect(waveform.voicedContinuity(in: SampleSpan(start: 940, end: 1550), clock: rate) == 1)
    #expect(waveform.voicedContinuity(in: SampleSpan(start: 1600, end: 2190), clock: rate) == 0)
}

@Test func publishedGraphemesAndManualBoundariesAreValidated() throws {
    let segments = [KaraokeTiming.Syllable(text: "Ca", start: 0.51, end: 0.72),
                    .init(text: "fe\u{301}!", start: 0.74, end: 0.98)]
    let word = try KaraokeTiming.Word(index: 3, text: "Cafe\u{301}!", baseline: [0.5, 1], reliable: true, manual: true,
                                      approvedStart: nil, approvedEnd: nil, syllables: segments)
    #expect(word.syllables[1].graphemes.count == 3)
    #expect(throws: PhoneticError.self) {
        try KaraokeTiming.Word(index: 3, text: "Café!", baseline: [0.5, 1], reliable: true, manual: true,
                               approvedStart: nil, approvedEnd: nil, syllables: segments)
    }
    #expect(throws: PhoneticError.self) {
        try KaraokeTiming.Word(index: 3, text: "Cafe\u{301}!", baseline: [0.5, 1], reliable: true, manual: true,
                               approvedStart: 0.51, approvedEnd: nil, syllables: segments)
    }
}

@Test func releaseTrackingExtendsAVowelAndAvoidsExtendingAStop() throws {
    let support = ArticulationFeatures(periodicity: 0.90, pitchHz: 180, envelope: [0.4,0.3,0.2,0.1])
    let frames = (0..<180).map { frame in
        SpectralFeatures(rms: frame < 110 ? 0.06 : 0, flux: 0, highFrequencyRatio: 0.08,
                         centroidHz: 600, articulation: support)
    }
    let coarse = SampleSpan(start: 100, end: 200)
    let result = try #require(ArticulationRelease.locate(symbol: "a", range: coarse, nextOnset: 770, sampleRate: 1000, hop: 5, features: frames))
    #expect(result.end == 550)
    #expect(result.sound == .vowel)
    #expect(ArticulationRelease.locate(symbol: "t", range: coarse, nextOnset: 770, sampleRate: 1000, hop: 5, features: frames) == nil)
}
