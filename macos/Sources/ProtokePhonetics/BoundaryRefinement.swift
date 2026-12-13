import Foundation

public struct SpectralFeatures: Equatable, Sendable {
    public let rms: Float
    public let flux: Float
    public let highFrequencyRatio: Float
    public let centroidHz: Float?
    public let articulation: ArticulationFeatures?

    public init(rms: Float, flux: Float, highFrequencyRatio: Float, centroidHz: Float? = nil,
                articulation: ArticulationFeatures? = nil) {
        self.rms = rms
        self.flux = flux
        self.highFrequencyRatio = highFrequencyRatio
        self.centroidHz = centroidHz
        self.articulation = articulation
    }
}

public struct BoundaryAssessment: Codable, Equatable, Sendable {
    public struct Edge: Codable, Equatable, Sendable {
        public enum Reason: String, Codable, Equatable, Sendable {
            case improvedSpectralEvidence, continuousArticulation, sustainedBodyCandidate, durationContinuation, noStrongerEvidence, disabled
        }
        public let original: Int64
        public let proposed: Int64?
        public let selected: Int64
        public let reason: Reason
    }
    public let onset: Edge
    public let offset: Edge
}

/// A conservative second pass for clear changes near a coarse frame edge.
/// A sustained CTC blank or an ambiguous spectral change keeps the coarse edge.
public struct BoundaryRefiner: Sendable {
    public enum Policy: String, Sendable { case legacy, onset, offset, selective, adaptive, articulation }

    public init() {}

    public func refine(_ report: PhoneticAlignment, features: [SpectralFeatures], hop: Int,
                       radiusMilliseconds: Int = 150, policy: Policy = .legacy) throws -> PhoneticAlignment {
        try Task.checkCancellation()
        guard (1...384_000).contains(report.sampleRate), report.sampleCount > 0,
              (1...report.sampleRate).contains(hop), (1...500).contains(radiusMilliseconds),
              Int64(features.count) == (report.sampleCount - 1) / Int64(hop) + 1,
              features.allSatisfy({ $0.rms.isFinite && $0.flux.isFinite && $0.highFrequencyRatio.isFinite }) else {
            throw PhoneticError.invalid("Spectral features do not match the alignment clock.")
        }
        let phones = report.lines.flatMap(\.words).flatMap { word -> [(PhoneAlignment?, SampleSpan)] in
            if let lock = word.lockedSpan { return [(nil, lock)] }
            return word.syllables.flatMap(\.phones).compactMap { phone in phone.span.map { (phone, $0) } }
        }
        let radius = Int64(report.sampleRate * radiusMilliseconds / 1000)
        var changes = [String: PhoneAlignment]()
        for index in phones.indices {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let (phone, span) = phones[index]
            guard let phone, phone.coarseSpan == nil, let symbol = phone.expected.symbol.first else { continue }
            let previous = index > 0 ? phones[index - 1].1.end : 0
            let next = index + 1 < phones.count ? phones[index + 1].1.start : report.sampleCount
            let left = previous + (span.start - previous + 1) / 2
            let right = span.end + (next - span.end) / 2
            let minimum = min(span.duration, Int64(hop))
            guard previous <= span.start, next >= span.end, minimum > 0 else { continue }
            let voiced = "aeiouyɑɐɒæɛəɚɝɜɞɘɤɨɪɵɶɔœøɯʊʌɷʉʏmnŋɲɳ".contains(symbol)
            let continuous = voiced && index > 0 && span.start - previous < Int64(report.sampleRate / 20)
            let adaptive = policy == .adaptive || policy == .articulation
            let selective = policy == .selective || adaptive
            let onsetRadius = adaptive ? min(radius, max(2 * Int64(hop), span.duration + (span.start - previous) / 4)) : radius
            let offsetRadius = adaptive ? min(radius, max(2 * Int64(hop), span.duration + (next - span.end) / 4)) : radius
            let suggestedStart = policy == .offset ? span.start : estimate(
                near: span.start, lower: max(left, span.start - onsetRadius),
                upper: min(span.end - minimum, span.start + onsetRadius), onset: true,
                symbol: symbol, hop: hop, features: features)
            let start = selective && continuous ? span.start : suggestedStart
            let acousticEnd = policy == .onset ? span.end : estimate(
                near: span.end, lower: max(start + minimum, span.end - offsetRadius),
                upper: min(right, span.end + offsetRadius), onset: false,
                symbol: symbol, hop: hop, features: features)
            let release = policy == .articulation ? ArticulationRelease.locate(symbol: symbol, range: span, nextOnset: next,
                 sampleRate: report.sampleRate, hop: hop, features: features) : nil
            let end = release?.end ?? acousticEnd
            var changed = phone
            if start != span.start || end != span.end {
                changed = phone.refined(to: SampleSpan(start: start, end: end), hop: hop)
            }
            if policy != .legacy {
                let sustain = selective && voiced && end == span.end
                    ? sustainedBody(from: span.end, limit: next, hop: hop, features: features)
                    : nil
                let onsetReason: BoundaryAssessment.Edge.Reason =
                    policy == .offset ? .disabled : selective && continuous ? .continuousArticulation :
                    start != span.start ? .improvedSpectralEvidence : .noStrongerEvidence
                let offsetReason: BoundaryAssessment.Edge.Reason =
                    policy == .onset ? .disabled : release != nil ? .durationContinuation : sustain != nil ? .sustainedBodyCandidate :
                    end != span.end ? .improvedSpectralEvidence : .noStrongerEvidence
                changed = changed.assessing(BoundaryAssessment(
                    onset: .init(original: span.start, proposed: suggestedStart == span.start ? nil : suggestedStart,
                                 selected: start, reason: onsetReason),
                    offset: .init(original: span.end, proposed: sustain ?? (end == span.end ? nil : end),
                                  selected: end, reason: offsetReason)
                ))
                if let release { changed.releaseSupport = release }
            }
            changes[phone.id] = changed
        }
        let lines = report.lines.map { line in
            LineAlignment(id: line.id, words: line.words.map { word in
                WordAlignment(id: word.id, syllables: word.syllables.map { syllable in
                    SyllableAlignment(id: syllable.id, phones: syllable.phones.map { changes[$0.id] ?? $0 },
                                      nucleus: syllable.nucleus, stress: syllable.stress)
                }, event: word.event, lockedSpan: word.lockedSpan, anchorShiftSamples: word.anchorShiftSamples, review: word.review)
            })
        }
        var output = PhoneticAlignment(version: report.version, lyrics: report.lyrics, pronunciations: report.pronunciations,
                                 model: report.model, sampleRate: report.sampleRate, sampleCount: report.sampleCount,
                                 lines: lines, unassigned: report.unassigned, evidenceKey: report.evidenceKey)
        if var performance = report.performance {
            let before = report.lines.flatMap(\.words).map(\.span)
            let after = lines.flatMap(\.words).map(\.span)
            performance = performance.withSpectralCandidates(original: before, refined: after)
            output.performance = performance
        }
        return output
    }

    /// Explore the low-flux voiced body after a CTC emission. This is a review
    /// proposal because similar evidence can come from harmonies or reverb.
    private func sustainedBody(from sample: Int64, limit: Int64, hop: Int,
                               features: [SpectralFeatures]) -> Int64? {
        let frame = Int(sample / Int64(hop))
        let end = min(features.count, Int(limit / Int64(hop)))
        guard frame >= 2, frame + 8 < end, let centroid = features[frame - 2].centroidHz,
              centroid > 0 else { return nil }
        let initial = features[frame - 2]
        guard initial.rms > 0.001, initial.highFrequencyRatio < 0.18 else { return nil }
        var last = frame
        var unstable = 0
        for i in frame..<end {
            let item = features[i]
            let consistent = item.rms >= initial.rms * 0.4 && item.highFrequencyRatio < 0.20 && item.flux < 0.20
                && abs((item.centroidHz ?? 0) - centroid) < max(320, centroid * 0.28)
            unstable = consistent ? 0 : unstable + 1
            if unstable > 2 { break }
            if consistent { last = i }
        }
        return last - frame >= 8 ? Int64(last) * Int64(hop) : nil
    }

    private func estimate(near sample: Int64, lower: Int64, upper: Int64, onset: Bool, symbol: Character,
                          hop: Int, features: [SpectralFeatures]) -> Int64 {
        // Keep unknown classes on the posterior grid.
        let fricative = "fsʃʒzθðçxɣhɸβvɦ".contains(symbol)
        let vowelOrNasal = "aeiouyɑɐɒæɛəɚɝɜɞɘɤɨɪɵɶɔœøɯʊʌɷʉʏmnŋɲɳ".contains(symbol)
        let stop = "ptkbdɡgʔ".contains(symbol)
        guard fricative || vowelOrNasal || stop else { return sample }
        let step = Int64(hop)
        let from = max(2, Int((max(0, lower) + step - 1) / step))
        let through = min(features.count - 3, Int(upper / step))
        guard from <= through else { return sample }
        func score(_ frame: Int) -> Float? {
            let time = Int64(frame) * step
            let before = features[frame - 2]
            let after = features[frame + 2]
            let strong = onset ? after : before
            let weak = onset ? before : after
            let contrast = log((max(0, strong.rms) + 0.0001) / (max(0, weak.rms) + 0.0001))
            guard contrast > 0.26, strong.rms > 0.0005 else { return nil }
            let highChange = strong.highFrequencyRatio - weak.highFrequencyRatio
            let flux = features[frame].flux
            let acoustic: Float
            if fricative {
                guard strong.highFrequencyRatio > 0.25, highChange > 0.07 else { return nil }
                acoustic = min(contrast, 1.2) + highChange * 2 + flux * 0.4
            } else if stop {
                guard flux > 0.10 else { return nil }
                acoustic = min(contrast, 1.2) + flux
            } else {
                guard strong.highFrequencyRatio < 0.25 else { return nil }
                acoustic = min(contrast, 1.3) + flux * 0.2
            }
            // Prefer a nearby landmark even when a distant change is louder.
            return acoustic - Float(abs(time - sample)) / Float(step * 50)
        }
        var best = sample
        let coarse = Int((sample + step / 2) / step)
        let current = (2...(features.count - 3)).contains(coarse) ? score(coarse) : nil
        var strength = max(0.80, (current ?? 0) + 0.10)
        for frame in from...through {
            if let candidate = score(frame), candidate > strength {
                best = Int64(frame) * step
                strength = candidate
            }
        }
        return best
    }
}
