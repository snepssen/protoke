import Foundation

public struct TimingAnchor: Codable, Equatable, Sendable {
    public let sample: Int64
    /// Optional soft influence on the path, from zero to one.
    public let weight: Float
    public let endSample: Int64?
    public init(sample: Int64, weight: Float, endSample: Int64? = nil) {
        self.sample = sample
        self.weight = weight
        self.endSample = endSample
    }
}

public struct PhoneAlignment: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let expected: ExpectedPhone
    public let span: SampleSpan?
    public let observed: String?
    public let alternatives: [String]
    /// Mean log posterior of the expected label in the selected frames.
    public let recognitionScore: Float?
    /// Start and end are initially quantised to a frame bin.
    public let boundaryResolutionSamples: Int?
    /// Present when local spectral evidence moved at least one edge.
    public private(set) var coarseSpan: SampleSpan? = nil
    public private(set) var spectralHopSamples: Int? = nil
    public private(set) var boundaryAssessment: BoundaryAssessment? = nil
    public internal(set) var releaseSupport: ArticulationRelease? = nil

    func assessing(_ assessment: BoundaryAssessment) -> Self {
        var result = self
        result.boundaryAssessment = assessment
        return result
    }

    func refined(to span: SampleSpan, hop: Int) -> Self {
        var result = Self(id: id, expected: expected, span: span, observed: observed, alternatives: alternatives,
                          recognitionScore: recognitionScore, boundaryResolutionSamples: boundaryResolutionSamples)
        result.coarseSpan = coarseSpan ?? self.span
        result.spectralHopSamples = hop
        return result
    }
}

public struct SyllableAlignment: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let phones: [PhoneAlignment]
    public let nucleus: Int?
    public let stress: ExpectedSyllable.Stress?
    public var span: SampleSpan? { .covering(phones.compactMap(\.span)) }
    public var nucleusSpan: SampleSpan? { nucleus.flatMap { phones[$0].span } }
}

public struct WordAlignment: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let syllables: [SyllableAlignment]
    public let event: VocalEvent?
    public let lockedSpan: SampleSpan?
    public let anchorShiftSamples: Int64?
    public let review: [ReviewReason]

    public enum ReviewReason: String, Codable, Equatable, Sendable {
        case noPronunciation, unsupportedPhone, missingPhone, weakRecognition
        case disagreesWithASR, nonLexical, competingPronunciations
    }

    public var span: SampleSpan? { lockedSpan ?? .covering(syllables.compactMap(\.span)) }
}

public struct LineAlignment: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let words: [WordAlignment]
    public var span: SampleSpan? { .covering(words.compactMap(\.span)) }
}

/// Vocal evidence between aligned units can exist without a corresponding word.
public struct UnassignedVocalEvidence: Codable, Equatable, Sendable {
    public let span: SampleSpan
    public let label: String
    public let event: VocalEvent
}

public struct PhoneticAlignment: Codable, Equatable, Sendable {
    public let version: Int
    public let lyrics: LyricSource
    public let pronunciations: [PronouncedWord]
    public let model: AcousticModelIdentity
    public let sampleRate: Int
    public let sampleCount: Int64
    public let lines: [LineAlignment]
    public let unassigned: [UnassignedVocalEvidence]
    public let evidenceKey: String?
    public internal(set) var performance: PerformanceReconstruction? = nil
    public internal(set) var enhancement: TimingEnhancement? = nil
    public var karaoke: KaraokeTiming? = nil

    public struct Summary: Codable, Equatable, Sendable {
        public let processedWords: Int
        public let alignedWords: Int
        public let alignedSyllables: Int
        public let alignedPhones: Int
        public let unassignedEvents: Int
        public let relocatedWords: Int
        public let reviewWords: Int
    }

    public var summary: Summary {
        let words = lines.flatMap(\.words)
        let syllables = words.flatMap(\.syllables)
        return Summary(processedWords: words.count, alignedWords: words.count { $0.span != nil },
                       alignedSyllables: syllables.count { $0.span != nil },
                       alignedPhones: syllables.flatMap(\.phones).count { $0.span != nil },
                       unassignedEvents: unassigned.count,
                       relocatedWords: words.count { $0.review.contains(.disagreesWithASR) },
                       reviewWords: words.count { !$0.review.isEmpty })
    }

    public static let currentVersion = 1

    public static func read(_ data: Data) throws -> Self {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).version
        guard version == currentVersion else {
            throw PhoneticError.invalid("Alignment report version \(version) is unsupported.")
        }
        let report = try decoder.decode(Self.self, from: data)
        guard (1...384_000).contains(report.sampleRate), report.sampleCount > 0 else {
            throw PhoneticError.invalid("The alignment report has an invalid timebase.")
        }
        func valid(_ span: SampleSpan?) -> Bool {
            span.map { 0 <= $0.start && $0.start < $0.end && $0.end <= report.sampleCount } ?? true
        }
        func validAssessment(_ value: BoundaryAssessment?) -> Bool {
            guard let value else { return true }
            return [value.onset, value.offset].allSatisfy { edge in
                [edge.original, edge.selected].allSatisfy { (0...report.sampleCount).contains($0) }
                    && (edge.proposed.map { (0...report.sampleCount).contains($0) } ?? true)
            }
        }
        guard report.lyrics == LyricSource(report.lyrics.text),
              report.pronunciations.map(\.wordID) == report.lyrics.words.map(\.id),
              report.lines.map(\.id) == report.lyrics.lines.map(\.id),
              zip(report.lines, report.lyrics.lines).allSatisfy({ line, source in
                  line.words.map(\.id) == source.words.map(\.id) && line.words.allSatisfy { word in
                      valid(word.lockedSpan) && word.syllables.enumerated().allSatisfy { index, syllable in
                          syllable.id == "\(word.id)/\(index)"
                              && (syllable.nucleus.map(syllable.phones.indices.contains) ?? true)
                              && syllable.phones.enumerated().allSatisfy { index, phone in
                                  phone.id == "\(syllable.id)/\(index)" && valid(phone.span) && valid(phone.coarseSpan)
                                      && validAssessment(phone.boundaryAssessment)
                              }
                      }
                  }
              }), report.unassigned.allSatisfy({ valid($0.span) }),
              report.performance?.isValid(for: report) ?? true,
              report.enhancement?.isValid(for: report) ?? true else {
            throw PhoneticError.invalid("The alignment report has invalid source mappings or sample spans.")
        }
        return report
    }
}
