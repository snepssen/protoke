import Foundation
import ProtokeAcoustics
import ProtokePhonetics

struct ProjectRecognition: Decodable {
    struct Word: Decodable {
        let text: String
        let start: Double
        let end: Double
        let timing_reliable: Bool?
        let manual: Bool?
        let manualUntimed: Bool?

        func span(in evidence: AcousticEvidence) -> SampleSpan? {
            let rate = Double(evidence.sampleRate)
            guard start.isFinite, end.isFinite, start >= 0, end > start,
                  start < Double(evidence.sampleCount) / rate else { return nil }
            let start = Int64((start * rate).rounded())
            let end = Int64((min(end, Double(evidence.sampleCount) / rate) * rate).rounded())
            return start < end ? SampleSpan(start: start, end: end) : nil
        }
    }

    let lyrics: String
    let transcript: [Word]
    let baseline: [Word]

    func run(inference: InferenceResult, input: AcousticInput, espeak: URL,
             reportStage: (String) -> Void) throws -> PhoneticAlignment {
        let source = LyricSource(lyrics)
        let evidence = inference.evidence
        let phonemizer = ESpeakPhonemizer(executable: espeak)
        let pronunciation = try preparePronunciations(for: source, language: "en-us", using: phonemizer)
        let observation = transcript.compactMap { word in
            word.span(in: evidence).map { ObservedTranscriptWord(text: word.text, span: $0) }
        }
        var anchors = [String: TimingAnchor]()
        var locks = [String: SampleSpan]()
        var protected = [String: BaselineWordTiming]()
        let pieces = baseline.map { LyricSource($0.text).words }
        if pieces.flatMap({ $0 }).map({ $0.text.lowercased() }) == source.words.map({ $0.text.lowercased() }) {
            var index = 0
            for (word, pieces) in zip(baseline, pieces) {
                let part = source.words[index..<(index + pieces.count)]
                index += pieces.count
                guard let first = part.first else { continue }
                if word.manualUntimed == true {
                    for token in part { protected[token.id] = .init(span: nil, status: .deliberatelyUntimed) }
                } else if word.timing_reliable != false, let span = word.span(in: evidence) {
                    if word.manual == true {
                        locks[first.id] = span
                        for token in part.dropFirst() { protected[token.id] = .init(span: nil, status: .deliberatelyUntimed) }
                    } else {
                        anchors[first.id] = .init(sample: span.start, weight: 0.6, endSample: span.end)
                    }
                }
            }
        }
        reportStage("reconstructing")
        let waveform = try RepetitionAudio.prepare(input)
        let report = try PerformanceAligner().align(lyrics: source, pronunciations: pronunciation,
            evidence: evidence, anchors: anchors, locks: locks, transcript: observation,
            phonemizer: phonemizer, waveform: waveform, evidenceKey: inference.cacheKey,
            mode: .hybrid, improvedDisplacement: true, repeatSearch: .acoustic, missingSuggestions: true)
        reportStage("refining")
        let refined = try Spectrogram.refine(report, with: input, policy: .articulation)
        return try TimingEnhancer().enhance(refined, baseline: protected, waveform: waveform)
    }
}
