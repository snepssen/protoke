import Foundation

public struct ObservedTranscriptWord: Codable, Equatable, Sendable {
    public let text: String
    public let span: SampleSpan

    public init(text: String, span: SampleSpan) {
        self.text = text
        self.span = span
    }
}

public struct PerformanceCandidate: Codable, Equatable, Sendable {
    public enum Path: String, Codable, Equatable, Sendable {
        case global, regional, asr, manual, spectral, retrieval
    }

    public let path: Path
    public let span: SampleSpan
    public let pronunciationIndex: Int?
    public let presentPhones: Int
    public let expectedPhones: Int
    public let meanLogPosterior: Float?
    public let durationSamples: Int64
    public let largestInterphoneGapSamples: Int64?
    public let displacementFromAnchor: Int64?
    /// Relative graph preference, used for ranking candidates within one decode.
    public let structuralScore: Float
    public var onsetLogPosterior: Float? = nil
    public var offsetLogPosterior: Float? = nil
}

public struct PerformanceDecision: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case matched, partial, incompleteRecognition, suspectedTruncation, unresolved, omissionCandidate, ambiguous
    }

    public enum Reason: String, Codable, Equatable, Sendable {
        case noAcousticCandidate, weakPhones, outsideAnchorWindow, corroboratedAnchor, competingLocations
        case boundedByAnchors, asrFallback, manualLock, pronunciationAlternative, neighbouringConflict
    }

    public let id: String
    public let status: Status
    public let originalASR: SampleSpan?
    public let anchorCorroborated: Bool
    public let window: SampleSpan?
    public let candidates: [PerformanceCandidate]
    public let proposed: PerformanceCandidate?
    public let accepted: PerformanceCandidate?
    public let reasons: [Reason]
}

public struct PerformedOccurrence: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case matched, partial, repeated, added, unidentified, possibleEcho
    }

    public enum Unit: String, Codable, Equatable, Sendable {
        case phone, syllable, word, phrase, fragment, acoustic
    }

    public let id: String
    public let span: SampleSpan
    public let kind: Kind
    public let unit: Unit
    public let sourceWordIDs: [String]
    public let text: String?
    public let repeatOf: String?
    public let acousticSimilarity: Float?
}

public struct PerformanceReconstruction: Codable, Equatable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Equatable, Sendable {
        case performance, regional, repetitions, hybrid

        var useRegions: Bool { self != .performance }
        public var useRepetitions: Bool { self == .repetitions || self == .hybrid }
    }

    public let mode: Mode
    public let words: [PerformanceDecision]
    public let events: [PerformedOccurrence]
    public private(set) var curatedOccurrenceIDs: [String]? = nil

    /// Candidate placement and accepted automatic placement answer different questions.
    public var candidateWords: Int { words.count { $0.proposed != nil } }
    public var acceptedWords: Int { words.count { $0.accepted != nil } }
    public var reviewWords: Int { words.count { $0.accepted == nil || $0.status == .ambiguous } }

    public func curating(_ ids: Set<String>) throws -> Self {
        guard ids.isSubset(of: Set(events.map(\.id))) else {
            throw PhoneticError.invalid("A curated occurrence is outside this report.")
        }
        var result = self
        result.curatedOccurrenceIDs = events.map(\.id).filter(ids.contains)
        return result
    }

    func withSpectralCandidates(original: [SampleSpan?], refined: [SampleSpan?]) -> Self {
        let updated = words.enumerated().map { index, word in
            guard let initial = word.proposed, initial.span == original[index],
                  let changed = refined[index], changed != initial.span else { return word }
            let proposal = PerformanceCandidate(path: .spectral, span: changed,
                                                pronunciationIndex: initial.pronunciationIndex,
                                                presentPhones: initial.presentPhones, expectedPhones: initial.expectedPhones,
                                                meanLogPosterior: initial.meanLogPosterior, durationSamples: changed.duration,
                                                largestInterphoneGapSamples: initial.largestInterphoneGapSamples,
                                                displacementFromAnchor: word.originalASR.map { changed.start - $0.start },
                                                structuralScore: initial.structuralScore,
                                                onsetLogPosterior: initial.onsetLogPosterior,
                                                offsetLogPosterior: initial.offsetLogPosterior)
            return PerformanceDecision(id: word.id, status: word.status, originalASR: word.originalASR,
                                       anchorCorroborated: word.anchorCorroborated, window: word.window,
                                       candidates: word.candidates + [proposal], proposed: word.proposed,
                                       accepted: word.accepted, reasons: word.reasons)
        }
        return Self(mode: mode, words: updated, events: events, curatedOccurrenceIDs: curatedOccurrenceIDs)
    }

    func isValid(for report: PhoneticAlignment) -> Bool {
        let ids = report.lyrics.words.map(\.id)
        let idSet = Set(ids)
        func valid(_ span: SampleSpan) -> Bool { 0 <= span.start && span.start < span.end && span.end <= report.sampleCount }
        guard words.map(\.id) == ids,
              words.allSatisfy({ word in
                  (word.originalASR.map(valid) ?? true) && (word.window.map(valid) ?? true) &&
                  word.candidates.allSatisfy { valid($0.span) && $0.structuralScore.isFinite } &&
                  [word.proposed, word.accepted].compactMap { $0 }.allSatisfy(word.candidates.contains)
              }),
              Set(events.map(\.id)).count == events.count,
              events.allSatisfy({ event in
                  valid(event.span) && Set(event.sourceWordIDs).isSubset(of: idSet) &&
                  (event.acousticSimilarity.map { (-1...1).contains($0) } ?? true)
              }) else { return false }
        let eventIDs = Set(events.map(\.id))
        return zip(events, events.dropFirst()).allSatisfy { $0.span.start <= $1.span.start }
            && events.allSatisfy { $0.repeatOf.map(eventIDs.contains) ?? true }
            && (curatedOccurrenceIDs.map { Set($0).isSubset(of: eventIDs) } ?? true)
    }
}

public enum PerformanceDisplayPolicy: Sendable { case written, highlightRepeats, reconstructed, curated, glitch }

public struct PerformanceDisplayCue: Equatable, Sendable {
    public let span: SampleSpan
    public let sourceWordIDs: [String]
    public let text: String?
    public let occurrenceID: String?
}

public extension PhoneticAlignment {
    /// Projects timing only. The written lyric source remains available to renderers.
    func performanceCues(_ policy: PerformanceDisplayPolicy) -> [PerformanceDisplayCue] {
        guard let performance else { return [] }
        let textByID = Dictionary(uniqueKeysWithValues: lyrics.words.map { ($0.id, $0.text) })
        let written = performance.words.compactMap { word -> PerformanceDisplayCue? in
            guard let accepted = word.accepted else { return nil }
            return PerformanceDisplayCue(span: accepted.span, sourceWordIDs: [word.id],
                                         text: textByID[word.id], occurrenceID: nil)
        }
        if policy == .written { return written }
        let curated = Set(performance.curatedOccurrenceIDs ?? [])
        let extra = performance.events.compactMap { event -> PerformanceDisplayCue? in
            switch policy {
            case .written: return nil
            case .highlightRepeats: guard event.kind == .repeated else { return nil }
            case .reconstructed: guard event.kind == .repeated || event.kind == .added else { return nil }
            case .curated: guard curated.contains(event.id) else { return nil }
            case .glitch: guard event.kind == .repeated, event.unit == .fragment || event.unit == .phone else { return nil }
            }
            let display = policy == .highlightRepeats || policy == .glitch ? nil : event.text
            return PerformanceDisplayCue(span: event.span, sourceWordIDs: event.sourceWordIDs,
                                         text: display, occurrenceID: event.id)
        }
        return ((policy == .curated || policy == .glitch ? [] : written) + extra).sorted { $0.span.start < $1.span.start }
    }

    func curatingPerformance(_ ids: Set<String>) throws -> Self {
        var result = self
        result.performance = try performance?.curating(ids)
        return result
    }
}

/// Annotation format for evaluation. An occurrence links to the source if its identity is known.
/// Omitted words are explicitly enumerated so unannotated material stays outside evaluation.
public struct PerformanceAnnotation: Codable, Equatable, Sendable {
    public struct Event: Codable, Equatable, Sendable {
        public let id: String
        public let span: SampleSpan
        public let kind: PerformedOccurrence.Kind
        public let unit: PerformedOccurrence.Unit
        public let sourceWordIDs: [String]
        public let boundaryToleranceSamples: Int64?
    }

    public let sampleRate: Int
    public let sampleCount: Int64
    public let events: [Event]
    public let omittedSourceWordIDs: [String]
}
