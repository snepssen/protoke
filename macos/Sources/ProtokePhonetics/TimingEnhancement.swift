import Foundation

public struct BaselineWordTiming: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case asr, manuallyVerified, manuallyLocked, deliberatelyUntimed
    }

    public let span: SampleSpan?
    public let status: Status
    public let needsReview: Bool
    public let confidence: Float?

    public init(span: SampleSpan?, status: Status = .asr, needsReview: Bool = false, confidence: Float? = nil) {
        self.span = span
        self.status = status
        self.needsReview = needsReview
        self.confidence = confidence
    }
}

public struct TimingEnhancement: Codable, Equatable, Sendable {
    public enum Provenance: String, Codable, Sendable {
        case originalASR, preservedASR, phoneticRefinement, spectralRefinement, voicedContinuity, phoneticRecovery
        case structuralReconstruction, manuallyVerified, manuallyLocked, deliberatelyUntimed, unresolved, conflictingEvidence
    }

    public enum Review: String, Codable, Sendable {
        case timingImprovement, recovery, relocation, conflictingEvidence, possibleOmission, suspectedTruncation, unresolved
    }

    public struct Edge: Codable, Equatable, Sendable {
        public let sample: Int64
        public let provenance: Provenance
        public let support: Float?
    }

    public struct Word: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let baseline: BaselineWordTiming?
        public let onset: Edge?
        public let offset: Edge?
        public let review: Review?
        public let alternative: SampleSpan?
        public let incompleteRecognition: Bool
        /// A known syllable can coexist with unknown neighbours or a preserved word boundary.
        public let syllables: [Syllable]

        public var span: SampleSpan? {
            guard let onset, let offset else { return nil }
            return SampleSpan(start: onset.sample, end: offset.sample)
        }
        public var changedOnset: Bool { onset != nil && baseline?.span?.start != onset?.sample }
        public var changedOffset: Bool { offset != nil && baseline?.span?.end != offset?.sample }
    }

    public struct Syllable: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let span: SampleSpan
        public let phones: [PhoneAlignment]
    }

    public struct Approval: Codable, Equatable, Sendable {
        public var onset: Bool
        public var offset: Bool

        public init(onset: Bool, offset: Bool) {
            self.onset = onset
            self.offset = offset
        }
    }

    public struct ReviewRegion: Codable, Equatable, Sendable {
        public let wordIDs: [String]
        public let span: SampleSpan?
        public let categories: [Review]
    }

    public let words: [Word]
    public let regions: [ReviewRegion]
    public private(set) var approvals: [String: Approval]? = nil

    public func approving(_ selections: [String: Approval]) throws -> Self {
        let byID = Dictionary(uniqueKeysWithValues: words.map { ($0.id, $0) })
        guard selections.allSatisfy({ id, choice in
            guard let word = byID[id], choice.onset || choice.offset else { return false }
            if choice.onset && !word.changedOnset || choice.offset && !word.changedOffset { return false }
            let start = choice.onset ? word.onset?.sample : word.baseline?.span?.start
            let end = choice.offset ? word.offset?.sample : word.baseline?.span?.end
            return start.flatMap { a in end.map { a < $0 } } ?? false
        }) else { throw PhoneticError.invalid("An approved timing must include a valid onset and offset.") }
        var result = self
        result.approvals = selections
        return result
    }

    func isValid(for report: PhoneticAlignment) -> Bool {
        let ids = report.lyrics.words.map(\.id)
        let sourceIDs = Set(ids)
        func valid(_ span: SampleSpan?) -> Bool {
            span.map { 0 <= $0.start && $0.start < $0.end && $0.end <= report.sampleCount } ?? true
        }
        return words.map(\.id) == ids && words.allSatisfy { word in
            (word.onset == nil) == (word.offset == nil) && valid(word.span) && valid(word.baseline?.span)
                && valid(word.alternative) && word.syllables.allSatisfy { valid($0.span) }
        } && regions.allSatisfy { Set($0.wordIDs).isSubset(of: sourceIDs) && valid($0.span) }
            && (approvals == nil || (try? approving(approvals ?? [:])) != nil)
    }
}

public struct TimingEnhancer: Sendable {
    public init() {}

    public func enhance(_ report: PhoneticAlignment, baseline explicit: [String: BaselineWordTiming] = [:],
                        spectral: Bool = true, durationEvidence: Bool = true,
                        waveform: PerformanceWaveform? = nil) throws -> PhoneticAlignment {
        guard let performance = report.performance else {
            throw PhoneticError.invalid("The enhancement overlay requires a performance report.")
        }
        let ids = report.lyrics.words.map(\.id)
        guard Set(explicit.keys).isSubset(of: Set(ids)), explicit.values.allSatisfy({ timing in
            (timing.status != .deliberatelyUntimed || timing.span == nil)
                && (timing.status == .asr || timing.status == .deliberatelyUntimed || timing.span != nil)
                && (timing.span.map { 0 <= $0.start && $0.start < $0.end && $0.end <= report.sampleCount } ?? true)
                && (timing.confidence.map { $0.isFinite && (0...1).contains($0) } ?? true)
        }) else { throw PhoneticError.invalid("Baseline timing must match the source, sample clock and manual status.") }

        let acoustic = report.lines.flatMap(\.words)
        let original = zip(acoustic, performance.words).map { word, decision -> BaselineWordTiming? in
            if let locked = word.lockedSpan { return .init(span: locked, status: .manuallyLocked) }
            if let existing = explicit[word.id] { return existing }
            return decision.originalASR.map { BaselineWordTiming(span: $0) }
        }
        let rate = Int64(report.sampleRate)
        if let waveform {
            guard (4000...16000).contains(waveform.sampleRate),
                  abs(Double(waveform.samples.count) / Double(waveform.sampleRate) - Double(report.sampleCount) / Double(rate)) <= 0.05,
                  waveform.samples.allSatisfy(\.isFinite) else {
                throw PhoneticError.invalid("The duration waveform must share the alignment's sample clock.")
            }
        }
        var right = [Int64](repeating: report.sampleCount, count: ids.count)
        var next = report.sampleCount
        for i in ids.indices.reversed() {
            right[i] = next
            if let span = original[i]?.span { next = span.start }
        }
        var left: Int64 = 0
        var words = [TimingEnhancement.Word]()
        for index in ids.indices {
            if index.isMultiple(of: 32) { try Task.checkCancellation() }
            let word = try enhanceWord(performance.words[index], acoustic[index], baseline: original[index],
                                       low: left, high: right[index], rate: rate, spectral: spectral,
                                       durationEvidence: durationEvidence, waveform: waveform)
            words.append(word)
            if let span = word.span { left = max(span.end, original[index]?.span?.end ?? 0) }
        }
        var result = report
        result.enhancement = TimingEnhancement(words: words, regions: grouped(words, rate: rate))
        return result
    }

    private func enhanceWord(_ decision: PerformanceDecision, _ acoustic: WordAlignment,
                             baseline: BaselineWordTiming?, low: Int64, high: Int64, rate: Int64,
                             spectral: Bool, durationEvidence: Bool, waveform: PerformanceWaveform?) throws -> TimingEnhancement.Word {
        typealias Edge = TimingEnhancement.Edge
        typealias Provenance = TimingEnhancement.Provenance
        typealias Review = TimingEnhancement.Review
        let original = baseline?.span
        let acousticCandidates = decision.candidates.filter { $0.path == .global || $0.path == .regional }
        let incomplete = decision.reasons.contains(.weakPhones) || acoustic.review.contains(.missingPhone)
        let best = acousticCandidates.filter {
            $0.presentPhones >= 2 && $0.presentPhones * 4 >= $0.expectedPhones * 3 && ($0.meanLogPosterior ?? -.infinity) >= -1.65
        }.max { $0.structuralScore < $1.structuralScore }
        func output(_ onset: Edge?, _ offset: Edge?, review: Review? = nil, alternative: SampleSpan? = nil,
                    syllables: [TimingEnhancement.Syllable] = []) -> TimingEnhancement.Word {
            .init(id: decision.id, baseline: baseline, onset: onset, offset: offset, review: review,
                  alternative: alternative, incompleteRecognition: incomplete, syllables: syllables)
        }
        func edge(_ sample: Int64, _ provenance: Provenance, support: Float? = nil) -> Edge {
            Edge(sample: sample, provenance: provenance, support: support)
        }
        switch baseline?.status {
        case .deliberatelyUntimed: return output(nil, nil)
        case .manuallyLocked, .manuallyVerified:
            guard let original else { throw PhoneticError.invalid("A protected word requires a timing range.") }
            let source: Provenance = baseline?.status == .manuallyLocked ? .manuallyLocked : .manuallyVerified
            return output(edge(original.start, source), edge(original.end, source))
        case .asr, nil: break
        }

        let minDuration = max(1, rate * 6 / 100)
        if let original {
            let baseOnset = edge(original.start, .preservedASR), baseOffset = edge(original.end, .preservedASR)
            if decision.status == .suspectedTruncation {
                return output(baseOnset, baseOffset, review: .suspectedTruncation, alternative: decision.proposed?.span)
            }
            guard let candidate = best else { return output(baseOnset, baseOffset) }
            let onsetDistance = abs(candidate.span.start - original.start)
            let overlap = max(0, min(original.end, candidate.span.end) - max(original.start, candidate.span.start))
            if onsetDistance > rate / 2 && overlap * 2 < min(original.duration, candidate.span.duration) {
                return output(baseOnset, baseOffset, review: .relocation, alternative: candidate.span)
            }
            guard decision.status != .ambiguous, decision.anchorCorroborated,
                  onsetDistance <= rate * 28 / 100, overlap > 0 else {
                return output(baseOnset, baseOffset, review: decision.status == .ambiguous ? .conflictingEvidence : nil,
                              alternative: decision.status == .ambiguous ? candidate.span : nil)
            }
            let spectralCandidate = spectral && candidate.span == decision.proposed?.span
                ? decision.candidates.first { $0.path == .spectral } : nil
            let phones = acoustic.syllables.flatMap(\.phones)
            let last = phones.last
            let sustain = durationEvidence ? last.flatMap { phone -> Int64? in
                if let release = phone.releaseSupport, abs((phone.coarseSpan?.end ?? release.end) - candidate.span.end) <= rate / 20 {
                    return release.end
                }
                return phone.boundaryAssessment?.offset.reason == .sustainedBodyCandidate
                    && acoustic.span.map { abs($0.end - candidate.span.end) <= rate / 20 } == true
                    ? phone.boundaryAssessment?.offset.proposed : nil
            } : nil
            let onsetSample = spectralCandidate?.span.start ?? candidate.span.start
            let offsetSample = spectralCandidate?.span.end ?? candidate.span.end
            let onsetDelta = abs(onsetSample - original.start)
            let offsetDelta = abs(offsetSample - original.end)
            let connected = (candidate.largestInterphoneGapSamples ?? 0) <= rate * 35 / 100
            let boundedOnset = onsetSample >= min(low, original.start) && onsetSample <= original.end - minDuration
            let boundedOffset = offsetSample <= max(high, original.end) && offsetSample >= original.start + minDuration
            let goodStart = (candidate.onsetLogPosterior ?? -.infinity) >= -1.15
            let goodEnd = (candidate.offsetLogPosterior ?? -.infinity) >= -1.15
            var onset = baseOnset, offset = baseOffset
            if connected, goodStart, boundedOnset, onsetDelta >= rate / 50, onsetDelta <= rate * 18 / 100 {
                onset = edge(onsetSample, onsetSample == candidate.span.start ? .phoneticRefinement : .spectralRefinement,
                             support: candidate.onsetLogPosterior)
            }
            if connected, goodEnd, boundedOffset, offsetDelta >= rate / 50, offsetDelta <= rate * 16 / 100 {
                offset = edge(offsetSample, offsetSample == candidate.span.end ? .phoneticRefinement : .spectralRefinement,
                              support: candidate.offsetLogPosterior)
            }
            if let sustain, let lastSpan = last?.span, goodEnd, candidate.presentPhones == candidate.expectedPhones,
               sustain <= high, sustain - original.end >= rate * 16 / 100, sustain - original.end <= rate * 7 / 10,
               onsetDistance <= rate * 12 / 100,
               let support = last?.releaseSupport.flatMap({ $0.sound != .fricative ? $0.consistency : nil })
                 ?? waveform?.voicedContinuity(in: SampleSpan(start: max(lastSpan.start, lastSpan.end - rate / 20),
                                                                       end: sustain), clock: Int(rate)), support >= 0.65 {
                offset = edge(sustain, .voicedContinuity, support: support)
            }
            if offset.sample - onset.sample < minDuration { offset = baseOffset }
            let selected = SampleSpan(start: onset.sample, end: offset.sample)
            let changed = selected != original
            let sustained = sustain.flatMap { end in end > selected.end && end <= high ? SampleSpan(start: selected.start, end: end) : nil }
            return output(onset, offset, review: changed ? .timingImprovement : sustained.map { _ in .conflictingEvidence },
                          alternative: sustained, syllables: subdivisions(acoustic, for: selected, candidate: candidate, rate: rate))
        }

        let accepted = decision.accepted.flatMap { $0.path == .asr ? nil : $0 }
        let recovery = accepted ?? best
        if let recovery, decision.reasons.contains(.boundedByAnchors), decision.status != .ambiguous,
           let window = decision.window, window.duration <= rate * 5 / 2,
           recovery.span.start >= max(low, window.start), recovery.span.end <= min(high, window.end),
           recovery.span.duration >= minDuration, recovery.presentPhones * 5 >= recovery.expectedPhones * 4,
           (recovery.meanLogPosterior ?? -.infinity) >= -1.1,
           (recovery.largestInterphoneGapSamples ?? 0) <= rate * 35 / 100 {
            return output(edge(recovery.span.start, .phoneticRecovery, support: recovery.onsetLogPosterior),
                          edge(recovery.span.end, .phoneticRecovery, support: recovery.offsetLogPosterior), review: .recovery,
                          syllables: subdivisions(acoustic, for: recovery.span, candidate: recovery, rate: rate))
        }
        return output(nil, nil, review: decision.status == .omissionCandidate ? .possibleOmission : .unresolved,
                      alternative: recovery?.span ?? decision.candidates.first { $0.path == .retrieval }?.span)
    }

    private func subdivisions(_ acoustic: WordAlignment, for span: SampleSpan, candidate: PerformanceCandidate,
                              rate: Int64) -> [TimingEnhancement.Syllable] {
        guard let wordSpan = acoustic.span, abs(wordSpan.start - candidate.span.start) <= rate / 16,
              abs(wordSpan.end - candidate.span.end) <= rate / 16 else { return [] }
        return acoustic.syllables.compactMap { syllable in
            guard let timed = syllable.span, timed.start >= span.start, timed.end <= span.end,
                  syllable.nucleusSpan != nil,
                  syllable.phones.allSatisfy({ $0.span != nil && ($0.recognitionScore ?? -.infinity) >= -1.65 }) else { return nil }
            return .init(id: syllable.id, span: timed, phones: syllable.phones)
        }
    }

    private func grouped(_ words: [TimingEnhancement.Word], rate: Int64) -> [TimingEnhancement.ReviewRegion] {
        var regions = [TimingEnhancement.ReviewRegion]()
        var group = [TimingEnhancement.Word]()
        func flush() {
            guard !group.isEmpty else { return }
            let spans = group.compactMap { $0.span ?? $0.alternative }
            let categories = Set(group.compactMap(\.review)).sorted { $0.rawValue < $1.rawValue }
            regions.append(.init(wordIDs: group.map(\.id), span: .covering(spans), categories: categories))
            group.removeAll(keepingCapacity: true)
        }
        for word in words {
            guard word.review != nil else { flush(); continue }
            if let previous = group.last, let a = previous.span ?? previous.alternative, let b = word.span ?? word.alternative,
               b.start - a.end > rate * 2 { flush() }
            group.append(word)
        }
        flush()
        return regions
    }
}

public extension PhoneticAlignment {
    func approvingEnhancement(_ selections: [String: TimingEnhancement.Approval]) throws -> Self {
        var result = self
        result.enhancement = try enhancement?.approving(selections)
        return result
    }
}
