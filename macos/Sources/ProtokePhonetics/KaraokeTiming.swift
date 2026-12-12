import Foundation

/// A separate presentation projection. Word IDs in the analysis and the current
/// Sync draft are associated explicitly by the reviewer at publish time.
public struct KaraokeTiming: Codable, Equatable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Identifiable, Sendable {
        case word, syllable, progressive
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .word: "Word"
            case .syllable: "Syllable"
            case .progressive: "Progressive syllable"
            }
        }
    }

    public struct Syllable: Codable, Equatable, Sendable {
        public let text: String
        public let graphemes: [String]
        public var start: Double
        public var end: Double

        public init(text: String, start: Double, end: Double) {
            self.text = text
            graphemes = text.map(String.init)
            self.start = start
            self.end = end
        }
    }

    public struct Word: Codable, Equatable, Sendable {
        public let index: Int
        public let text: String
        public let baselineMicroseconds: [Int64]
        public let baselineReliable: Bool
        public let baselineManual: Bool
        public let approvedStart: Double?
        public let approvedEnd: Double?
        public let syllables: [Syllable]

        public init(index: Int, text: String, baseline: [Double], reliable: Bool, manual: Bool,
                    approvedStart: Double?, approvedEnd: Double?, syllables: [Syllable]) throws {
            guard index >= 0, !text.isEmpty, baseline.count == 2, baseline.allSatisfy(Self.validSeconds),
                  baseline[0] <= baseline[1],
                  [approvedStart, approvedEnd].compactMap({ $0 }).allSatisfy(Self.validSeconds),
                  (!manual || (approvedStart == nil && approvedEnd == nil)),
                  (reliable || (approvedStart == nil) == (approvedEnd == nil)) else {
                throw PhoneticError.invalid("The published timing must preserve the project's manual decisions.")
            }
            let start = approvedStart ?? baseline[0]
            let end = approvedEnd ?? baseline[1]
            guard (approvedStart == nil && approvedEnd == nil) || end - start >= 0.06 - 1e-8 else {
                throw PhoneticError.invalid("Published word timings must be at least 60 ms long.")
            }
            guard syllables.isEmpty || (
                syllables.count <= 32 && (reliable || approvedStart != nil) &&
                syllables.map(\.text).joined().utf8.elementsEqual(text.utf8) &&
                syllables.allSatisfy { syllable in
                    !syllable.text.isEmpty && Self.validSeconds(syllable.start) && Self.validSeconds(syllable.end)
                        && syllable.start >= start - 1e-8 && syllable.end <= end + 1e-8
                        && syllable.end - syllable.start >= 0.01 - 1e-8
                } && zip(syllables, syllables.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-8 }
            ) else {
                throw PhoneticError.invalid("Use consecutive, non-overlapping syllable timings within the selected word and preserve its spelling.")
            }
            self.index = index
            self.text = text
            baselineMicroseconds = baseline.map { Int64(($0 * 1_000_000).rounded(.toNearestOrEven)) }
            baselineReliable = reliable
            baselineManual = manual
            self.approvedStart = approvedStart
            self.approvedEnd = approvedEnd
            self.syllables = syllables
        }

        private static func validSeconds(_ position: Double) -> Bool {
            position.isFinite && (0...86_400).contains(position)
        }
    }

    public let version: Int
    public let audioSHA256: String
    public let mode: Mode
    public let words: [Word]
    public let rejectedWordIDs: [String]?
    public let approvedAlternatives: [String: SampleSpan]?

    public init(audioSHA256: String, mode: Mode, words: [Word], rejectedWordIDs: [String] = [],
                approvedAlternatives: [String: SampleSpan] = [:]) throws {
        guard audioSHA256.count == 64, audioSHA256.allSatisfy(\.isHexDigit),
              Set(words.map(\.index)).count == words.count else {
            throw PhoneticError.invalid("Choose one verified audio and one published range per source word.")
        }
        version = 1
        self.audioSHA256 = audioSHA256
        self.mode = mode
        self.words = words.sorted { $0.index < $1.index }
        self.rejectedWordIDs = !rejectedWordIDs.isEmpty ? rejectedWordIDs : nil
        self.approvedAlternatives = !approvedAlternatives.isEmpty ? approvedAlternatives : nil
    }
}
