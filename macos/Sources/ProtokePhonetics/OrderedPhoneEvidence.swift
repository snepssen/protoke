import Foundation

/// Local ordered evidence for pronunciation choice and anchor corroboration.
/// The matcher counts distinct frames and admits skipped phones and vocal insertions.
struct OrderedPhoneEvidence {
    struct Support {
        var phones = 0
        var gain: Float = 0
        var first: Int? = nil
        var last: Int? = nil

        var score: Float { Float(phones) + gain / 3 }
    }

    let evidence: AcousticEvidence
    let vocabulary: [String: Int]

    init(_ evidence: AcousticEvidence) {
        self.evidence = evidence
        vocabulary = Dictionary(uniqueKeysWithValues: evidence.labels.enumerated().map { ($1, $0) })
    }

    func support(for symbols: [String], in window: SampleSpan) -> Support {
        guard !symbols.isEmpty,
              let frames = frames(in: window) else { return Support() }
        var previous = [Support](repeating: Support(), count: symbols.count + 1)
        var row = previous
        let labels = symbols.map { vocabulary[$0] }
        for frame in frames {
            for i in labels.indices {
                let carried = previous[i + 1].score >= row[i].score ? previous[i + 1] : row[i]
                row[i + 1] = carried
                guard let label = labels[i], label != evidence.blankIndex else { continue }
                let score = evidence[frame, label]
                let blank = evidence[frame, evidence.blankIndex]
                guard score > -2.3, score - blank > -1.5 else { continue }
                // Concentrate the ordered search on emission peaks. A long plateau
                // provides one transition, even for adjacent copies of one label.
                if frame > 0, evidence[frame - 1, label] >= score { continue }
                if frame + 1 < evidence.frameCount, evidence[frame + 1, label] > score { continue }
                var matched = previous[i]
                matched.phones += 1
                matched.gain += score + 2.3
                matched.first = matched.first ?? frame
                matched.last = frame
                if matched.score > carried.score { row[i + 1] = matched }
            }
            swap(&row, &previous)
        }
        return previous[symbols.count]
    }

    func frames(in window: SampleSpan) -> Range<Int>? {
        let hop = Int64(evidence.frameHop)
        let lo = max(0, (window.start - evidence.firstFrameSample + hop - 1) / hop)
        let hi = min(Int64(evidence.frameCount), max(0, (window.end - evidence.firstFrameSample + hop - 1) / hop))
        return lo < hi ? Int(lo)..<Int(hi) : nil
    }
}
