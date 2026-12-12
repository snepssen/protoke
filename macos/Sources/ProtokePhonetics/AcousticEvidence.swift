import Foundation

public struct SampleSpan: Codable, Equatable, Sendable {
    public let start: Int64
    public let end: Int64

    public init(start: Int64, end: Int64) {
        self.start = start
        self.end = end
    }

    public var duration: Int64 { end - start }

    static func covering(_ spans: [Self]) -> Self? {
        guard let start = spans.map(\.start).min(), let end = spans.map(\.end).max() else { return nil }
        return Self(start: start, end: end)
    }
}

public struct AcousticModelIdentity: Codable, Equatable, Sendable {
    public let id: String
    public let revision: String
    public let license: String
    public let tokenKind: TokenKind
    public let languages: [String]

    public enum TokenKind: String, Codable, Equatable, Sendable { case phoneme, grapheme, tokenizer }

    public init(id: String, revision: String, license: String, tokenKind: TokenKind, languages: [String] = []) {
        self.id = id
        self.revision = revision
        self.license = license
        self.tokenKind = tokenKind
        self.languages = languages
    }
}

/// A fixed-hop posterior matrix in frame-major order. Sample positions use the analysis
/// sample rate and the playback origin. Edges delimit frame bins, not receptive fields.
public struct AcousticEvidence: Codable, Equatable, Sendable {
    public let model: AcousticModelIdentity
    public let sampleRate: Int
    public let sampleCount: Int64
    public let firstFrameSample: Int64
    public let frameHop: Int
    public let labels: [String]
    public let blankIndex: Int
    public let logProbabilities: [Float]

    public init(model: AcousticModelIdentity, sampleRate: Int, sampleCount: Int64,
                firstFrameSample: Int64, frameHop: Int, labels: [String], blankIndex: Int,
                logProbabilities: [Float]) {
        self.model = model
        self.sampleRate = sampleRate
        self.sampleCount = sampleCount
        self.firstFrameSample = firstFrameSample
        self.frameHop = frameHop
        self.labels = labels
        self.blankIndex = blankIndex
        self.logProbabilities = logProbabilities
    }

    public var frameCount: Int { labels.isEmpty ? 0 : logProbabilities.count / labels.count }

    public func validate() throws {
        guard !model.id.isEmpty, !model.revision.isEmpty, !model.license.isEmpty,
              (1...384_000).contains(sampleRate), (1...sampleRate).contains(frameHop),
              sampleCount > 0, (0..<sampleCount).contains(firstFrameSample),
              labels.count >= 2, labels.indices.contains(blankIndex),
              Set(labels).count == labels.count, labels.allSatisfy({ !$0.isEmpty }),
              frameCount > 0, logProbabilities.count.isMultiple(of: labels.count),
              Int64(frameCount - 1) <= (sampleCount - 1 - firstFrameSample) / Int64(frameHop),
              sampleCount <= Int64.max - Int64(frameHop),
              logProbabilities.allSatisfy({ $0.isFinite && (-1000...0).contains($0) }) else {
            throw PhoneticError.invalid("The acoustic posterior matrix or its timing metadata is invalid.")
        }
    }

    public func span(for frame: Int) -> SampleSpan {
        let start = firstFrameSample + Int64(frame) * Int64(frameHop)
        return SampleSpan(start: start, end: min(sampleCount, start + Int64(frameHop)))
    }

    public subscript(frame: Int, label: Int) -> Float { logProbabilities[frame * labels.count + label] }
}

public struct AcousticInput: Sendable {
    public let audio: URL
    public let vocalStem: URL?
    public let stemOffsetSeconds: Double

    public init(audio: URL, vocalStem: URL? = nil, stemOffsetSeconds: Double = 0) {
        self.audio = audio
        self.vocalStem = vocalStem
        self.stemOffsetSeconds = stemOffsetSeconds
    }
}

public struct InferenceResult: Sendable {
    public let evidence: AcousticEvidence
    public let cacheKey: String
    public let cacheHit: Bool

    public init(evidence: AcousticEvidence, cacheKey: String, cacheHit: Bool) {
        self.evidence = evidence
        self.cacheKey = cacheKey
        self.cacheHit = cacheHit
    }
}

public protocol AcousticInference: Sendable {
    func infer(_ input: AcousticInput, progress: @Sendable @escaping (Double) -> Void) async throws -> InferenceResult
}
