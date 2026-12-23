import Foundation

enum PilotPronunciationAnalysis {
    typealias Claim = PilotCompetingClaims.Claim
    struct Replay: Decodable {
        let rate: Int, hop: Int, sampleCount: Int
        let x: [Float], p: [Float], context: [Float], z: [Float]
        let words: [PilotWord]
        let lattices: [[PilotPronunciation]]?
        let preferred: [String?]?
        let archived: Archived?
    }

    struct Archived: Decodable {
        let coherence: [Float]
        let curves: [[Double]]
        let restart: [Double]
        let observations: [PilotOccurrence]
    }

    struct Diagnostic: Codable {
        let observations: [PilotOccurrence]
        let openStarts: [Int]
        let openReleases: [Int]
        let restartSamples: [Int]
        let baseline: [Claim]
        let temporal: [Claim]
        let accepted: [[PilotRole]]
    }

    static func run(_ evidence: PilotOccurrences, words: [PilotWord], lattices: [[PilotPronunciation]],
                    preferred: [String?]?, rules: [String:String], diagnostic: Bool, allowClipped: Bool = false
    ) throws -> (words: [PilotProtectedPresentation.Word], diagnostic: Diagnostic?) {
        guard words.count == lattices.count, preferred == nil || preferred?.count == words.count,
              words.count <= 8_000, words.allSatisfy({
                $0.endSample >= $0.startSample &&
                    (allowClipped || ($0.startSample >= 0 && $0.endSample <= evidence.f.sampleCount)) &&
                    !$0.text.isEmpty && $0.text.count <= 256
              }), zip(words,words.dropFirst()).allSatisfy({ $0.startSample <= $1.startSample })
        else { throw NativeAcousticPilot.Failure.clock }
        let plain = PilotOwnershipWindow(evidence,temporal:false)
        let overlay = PilotOwnershipWindow(evidence,temporal:true)
        let baseline = try PilotCompetingClaims(words:words,window:plain).decode(lattices:lattices,preferred:preferred)
        // The temporal overlay reuses E19's original pronunciation preference for archived replay.
        // On a fresh track, compute that preference from the baseline view once.
        let original = preferred ?? words.indices.map {
            PilotCompetingClaims(words:words,window:plain).preferred(lattices[$0],$0)
        }
        let temporal = try PilotCompetingClaims(words:words,window:overlay).decode(lattices:lattices,preferred:original)
        let accepted = PilotProtectedPresentation.resolve(words,baseline,temporal,window:overlay)
        let projected = words.indices.compactMap { i in
            return PilotProtectedPresentation.project(words[i],claim:baseline[i],active:accepted[i],rate:plain.rate,rules:rules)
        }
        let diagnostics = diagnostic ? Diagnostic(observations:evidence.observations,
            openStarts:evidence.openStarts,openReleases:evidence.openReleases,restartSamples:evidence.restartSamples,
            baseline:baseline,temporal:temporal,accepted:accepted) : nil
        return (projected,diagnostics)
    }
}
