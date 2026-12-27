import Foundation

/// Syllable-sized units beside the single sounds. Reads the finished acoustic evidence and changes none of it.
/// The Python reference is `research/e36/syllable36.py`.
struct PilotSyllables: Decodable {
    struct Units: Encodable, Equatable {
        let schema = "protoke.e36.syllable-units/1"
        let modelSHA256: String
        let starts: [Int], ends: [Int]
        let spans: [PilotInterval]
        static func == (a: Self, b: Self) -> Bool { a.modelSHA256 == b.modelSHA256 && a.starts == b.starts && a.ends == b.ends && a.spans == b.spans }
    }

    let schema: String
    let start: Double, end: Double, low: Double, apartMs: Double
    /// Window borders in milliseconds around a possible edge.
    let span: [Double]
    /// The ownership weights this was trained beside.
    let model: String
    let starts: [PilotOwnershipModels.Tree], ends: [PilotOwnershipModels.Tree]

    /// Means of nine tracks per window, four distances to clear edges, and the edge's own score.
    private var width: Int { (span.count - 1) * 9 + 5 }

    static func load(_ file: URL, ownership: String) throws -> Self {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size < 20_000_000 else { throw NativeAcousticPilot.Failure.model }
        let m = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)), open = 0.0..<1.0
        guard m.schema == "protoke.e36.syllable/1", m.model == ownership, open.contains(m.start), open.contains(m.end), open.contains(m.low), m.low > 0,
              (12...200).contains(m.apartMs), (3...40).contains(m.span.count), m.span.allSatisfy({ abs($0) <= 1_000 }), zip(m.span, m.span.dropFirst()).allSatisfy({ $0 < $1 }),
              m.starts.count == 80, m.ends.count == 80, (m.starts + m.ends).allSatisfy({ $0.valid(width: m.width, outputs: 1) })
        else { throw NativeAcousticPilot.Failure.model }
        return m
    }

    func units(_ evidence: PilotOccurrences, model: PilotOwnershipModels, chunk: Int, identity: String) throws -> Units {
        let f = evidence.f, n = f.frames, rate = Double(f.rate), step = f.step
        let raw = f.familyGrid(), smooth = PilotOccurrenceFeatures.filter(raw, weights: [Double](repeating: 1, count: 9))
        let wide = Int((0.4 / step).rounded(.toNearestOrEven))
        var total = [Double](repeating: 0, count: 9)                  // running sums, one row of nine per frame
        total.reserveCapacity((n + 1) * 9)
        for i in 0..<n {
            if i.isMultiple(of: chunk) { try Task.checkCancellation() }
            let row = f.familyInput(i, raw: raw, smooth: smooth)
            var values = model.families.map { model.forest($0, row, outputs: 1)[0] }
            values += [Double(f.x(i, 0) - f.levelRange(i, wide).high), Double(evidence.learned[0][i]), Double(evidence.learned[1][i]), Double(f.z(i, 5))]
            for k in 0..<9 { total.append(total[i * 9 + k] + values[k]) }
        }
        let weak = evidence.learned.map { NativeAcousticPilot.peaks($0, hop: step, threshold: Float(low)) }
        let clear = zip(weak, evidence.learned).map { peaks, score in peaks.filter { score[$0] >= 0.38 } }
        func frames(_ ms: Double) -> Int { Int((ms / 1000 / step).rounded(.toNearestOrEven)) }
        func describe(_ i: Int, _ axis: Int) -> [Float] {
            var out = [Float]()
            for (u, v) in zip(span, span.dropFirst()) {
                let a = min(n - 1, max(0, i + frames(u))), b = min(n, max(1, max(i + frames(v), a + 1)))
                for k in 0..<9 { out.append(Float((total[b * 9 + k] - total[a * 9 + k]) / Double(b - a))) }
            }
            for side in clear {
                for sign in [-1, 1] {
                    let near = side.filter { Double(($0 - i) * sign) > 0.012 / step }.map { Double(abs($0 - i)) * step }.min() ?? 0.4
                    out.append(Float(min(0.4, near)))
                }
            }
            return out + [evidence.learned[axis][i]]
        }
        let edges = [(starts, start), (ends, end)].enumerated().map { axis, rule -> [Int] in
            let found = weak[axis].filter { Double($0 * f.hop) > 0.025 * rate && Double($0 * f.hop) < Double(f.sampleCount) - 0.025 * rate }
                .map { (at: $0 * f.hop, score: model.forest(rule.0, describe($0, axis), outputs: 1)[0]) }
            var kept = [Int]()
            for edge in found.sorted(by: { ($1.score, $0.at) < ($0.score, $1.at) }) where edge.score >= rule.1 {
                if kept.allSatisfy({ Double(abs($0 - edge.at)) >= apartMs / 1000 * rate }) { kept.append(edge.at) }
            }
            return kept.sorted()
        }
        return Units(modelSHA256: identity, starts: edges[0], ends: edges[1], spans: PilotOccurrences.link(edges, rate: rate))
    }
}
