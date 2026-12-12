import Foundation

enum IndependentPhraseRetrieval {
    struct Hit {
        let sourceIDs: [String]
        let text: String
        let span: SampleSpan
        let original: SampleSpan
        let observed: SampleSpan?
        let similarity: Float?
    }

    private struct ObservedMatch {
        let span: SampleSpan
        let words: ArraySlice<ObservedTranscriptWord>
        let supporting: Int
    }

    static func lexical(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func find(report: PhoneticAlignment, decisions: [PerformanceDecision],
                     observations: [ObservedTranscriptWord], phoneEvidence: OrderedPhoneEvidence,
                     waveform: PerformanceWaveform?) throws -> [Hit] {
        let rate = Int64(report.sampleRate)
        var index = [String: [Int]]()
        let tokens = observations.map { lexical($0.text) }
        for i in tokens.indices { index[tokens[i], default: []].append(i) }
        let decisionByID = Dictionary(uniqueKeysWithValues: decisions.map { ($0.id, $0) })
        let pronunciations = Dictionary(uniqueKeysWithValues: report.pronunciations.map { ($0.wordID, $0.variants) })
        let phrases = report.lyrics.lines.map { $0.words.map { lexical($0.text) } }
        let occurrences = Dictionary(grouping: phrases, by: { $0 }).mapValues(\.count)
        let fingerprints = try waveform.map { try $0.fingerprintIndex() }
        var result = [Hit]()
        for (line, keys) in zip(report.lyrics.lines, phrases) {
            try Task.checkCancellation()
            guard (4...24).contains(keys.count), Set(keys).count >= 3, occurrences[keys] == 1 else { continue }
            let ids = line.words.map(\.id)
            let text = line.words.map(\.text).joined(separator: " ")
            let distinctive = keys.indices.sorted { (index[keys[$0]]?.count ?? 0, $0) < (index[keys[$1]]?.count ?? 0, $1) }
                .filter { (index[keys[$0]]?.count ?? 0) > 0 }.prefix(3)
            var starts = Set<Int>()
            for position in distinctive {
                for match in index[keys[position]] ?? [] where match >= position && match - position + keys.count <= tokens.count {
                    starts.insert(match - position)
                }
            }
            var retrieved = [ObservedMatch]()
            for start in starts.sorted() {
                let end = start + keys.count
                let nearest = observations[start..<end]
                guard let first = nearest.first, let last = nearest.last, last.span.end > first.span.start,
                      last.span.end - first.span.start <= rate * 22,
                      zip(nearest, nearest.dropFirst()).allSatisfy({ $1.span.start - $0.span.end <= rate * 3 / 2 }) else { continue }
                let aligned = keys.indices.filter { tokens[start + $0] == keys[$0] }
                guard aligned.count >= keys.count - max(1, keys.count / 5), Set(aligned.map { keys[$0] }).count >= 3 else { continue }
                let supported = aligned.count { i in
                    guard let pronunciation = pronunciations[ids[i]]?.first else { return false }
                    let phones = pronunciation.syllables.flatMap(\.phones).map(\.symbol)
                    let observed = observations[start + i].span
                    let range = SampleSpan(start: max(0, observed.start - rate / 10),
                                           end: min(report.sampleCount, observed.end + rate / 10))
                    let support = phoneEvidence.support(for: phones, in: range)
                    return phones.count >= 2 && support.phones >= 2 && support.phones * 3 >= phones.count * 2
                }
                if supported >= max(2, keys.count / 3) {
                    retrieved.append(ObservedMatch(span: SampleSpan(start: first.span.start, end: last.span.end),
                                                   words: nearest, supporting: supported))
                }
            }

            if let first = retrieved.first, retrieved.count > 1 {
                let basis = decisionByID[ids[0]]?.proposed?.span
                let originalStart = basis.flatMap { abs($0.start - first.span.start) <= rate * 2 / 5 ? $0.start : nil }
                    ?? first.span.start
                let original = SampleSpan(start: originalStart, end: first.span.end)
                var previous = first
                for extra in retrieved.dropFirst() where extra.supporting >= max(2, keys.count / 3) {
                    guard extra.span.start >= previous.span.end - rate / 5 else { continue }
                    let verified = try waveform.flatMap { try verify($0, first: first, second: extra, clock: report.sampleRate) }
                    let offset = extra.span.start + originalStart - first.span.start
                    let begin = verified.map { originalStart + $0.lag } ?? offset
                    guard 0 <= begin, begin < extra.span.end else { continue }
                    result.append(Hit(sourceIDs: ids, text: text, span: SampleSpan(start: begin, end: extra.span.end),
                                      original: original, observed: extra.span, similarity: verified?.similarity))
                    previous = extra
                }
            }

            guard let waveform, let fingerprints else { continue }
            let template = ids.compactMap { id -> SampleSpan? in
                guard let word = decisionByID[id], let candidate = word.proposed, word.anchorCorroborated,
                      candidate.presentPhones >= 2, candidate.span.duration >= rate * 65 / 1000 else { return nil }
                return candidate.span
            }
            // Both landmarks must come from the same coherent primary phrase.
            guard template.count >= 4, template.count * 3 >= keys.count * 2,
                  zip(template, template.dropFirst()).allSatisfy({ $1.start - $0.end < rate * 3 / 2 }),
                  let first = template.first, let last = template.last, last.start - first.start >= rate / 2,
                  last.end - first.start <= rate * 22 else { continue }
            let leading = decisionByID[ids[0]]?.proposed?.span ?? first
            let trailing = decisionByID[ids[ids.count - 1]]?.proposed?.span ?? last
            let original = SampleSpan(start: leading.start, end: trailing.end)
            let head = SampleSpan(start: first.start, end: first.start + rate * 65 / 1000)
            let tail = SampleSpan(start: last.start, end: last.start + rate * 65 / 1000)
            for location in fingerprints.locations(of: head.start, clock: report.sampleRate) {
                guard abs(location - head.start) > original.duration - rate / 10 else { continue }
                let window = SampleSpan(start: max(0, location - rate / 180), end: location + head.duration + rate / 180)
                guard let match = try waveform.matches(seed: head, in: window, clock: report.sampleRate).max(by: { $0.correlation < $1.correlation }),
                      match.gain >= 0.45 else { continue }
                let lag = match.span.start - head.start
                guard original.start + lag >= 0, original.end + lag <= report.sampleCount else { continue }
                let tailWindow = SampleSpan(start: tail.start + lag - rate / 160, end: tail.end + lag + rate / 160)
                guard let confirmation = try waveform.matches(seed: tail, in: tailWindow, clock: report.sampleRate)
                    .first(where: { $0.gain >= 0.45 && abs($0.span.start - tail.start - lag) <= rate / 160 }) else { continue }
                let shifted = SampleSpan(start: original.start + lag, end: original.end + lag)
                let earlier = lag < 0 ? shifted : original
                let later = lag < 0 ? original : shifted
                guard !result.contains(where: { $0.sourceIDs == ids && abs($0.span.start - later.start) <= rate / 3 }) else { continue }
                result.append(Hit(sourceIDs: ids, text: text, span: later, original: earlier, observed: nil,
                                  similarity: min(match.correlation, confirmation.correlation)))
            }
        }
        return result
    }

    private static func verify(_ waveform: PerformanceWaveform, first: ObservedMatch, second: ObservedMatch,
                               clock: Int) throws -> (lag: Int64, similarity: Float)? {
        let rate = Int64(clock)
        let firstWords = Array(first.words), secondWords = Array(second.words)
        var votes = [(lag: Int64, similarity: Float)]()
        for position in [1, firstWords.count / 2, firstWords.count - 2] {
            let source = firstWords[position].span, other = secondWords[position].span
            let center = source.start + min(rate / 20, source.duration / 4)
            let size = rate * 65 / 1000
            let seed = SampleSpan(start: center, end: center + size)
            let expected = center + other.start - source.start
            let search = SampleSpan(start: max(0, expected - rate / 5), end: expected + size + rate / 5)
            if let best = try waveform.matches(seed: seed, in: search, clock: clock)
                .max(by: { $0.correlation < $1.correlation }), best.gain >= 0.45 {
                votes.append((lag: best.span.start - center, similarity: best.correlation))
            }
        }
        return votes.first { a in votes.count { abs($0.lag - a.lag) <= rate / 150 } >= 2 }
    }
}
