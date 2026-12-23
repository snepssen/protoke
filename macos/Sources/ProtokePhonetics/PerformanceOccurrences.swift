import Foundation

enum PerformanceOccurrences {
    static func reconstruct(
        report: PhoneticAlignment, decisions: [PerformanceDecision],
        transcript: [ObservedTranscriptWord], phonemizer: (any Phonemizer)?,
        phoneEvidence: OrderedPhoneEvidence, waveform: PerformanceWaveform?, detectRepetitions: Bool,
        repeatSearch: PerformanceAligner.RepeatSearch
    ) throws -> [PerformedOccurrence] {
        let rate = Int64(report.sampleRate)
        let words = report.lyrics.words
        var events = [PerformedOccurrence]()
        var usedIDs = Set<String>()
        func append(span: SampleSpan, kind: PerformedOccurrence.Kind, unit: PerformedOccurrence.Unit,
                    words: [String] = [], text: String? = nil, parent: String? = nil, similarity: Float? = nil) {
            let base = "\(kind.rawValue):\(span.start):\(span.end)"
            var id = base
            var suffix = 2
            while !usedIDs.insert(id).inserted {
                id = "\(base):\(suffix)"
                suffix += 1
            }
            events.append(PerformedOccurrence(id: id, span: span, kind: kind, unit: unit,
                                              sourceWordIDs: words, text: text, repeatOf: parent,
                                              acousticSimilarity: similarity))
        }
        func overlap(_ a: SampleSpan, _ b: SampleSpan) -> Int64 { max(0, min(a.end, b.end) - max(a.start, b.start)) }
        for (word, decision) in zip(words, decisions) {
            guard let timing = decision.proposed else { continue }
            let kind: PerformedOccurrence.Kind = decision.status == .partial || decision.status == .suspectedTruncation ? .partial : .matched
            append(span: timing.span, kind: kind, unit: .word, words: [word.id], text: word.text)
        }
        for (word, decision) in zip(words, decisions) where decision.proposed == nil {
            guard let timing = decision.accepted,
                  !events.contains(where: { overlap($0.span, timing.span) > 0 }) else { continue }
            append(span: timing.span, kind: .matched, unit: .word, words: [word.id], text: word.text)
        }
        let primary = events.sorted { $0.span.start < $1.span.start }
        let primaryByID = Dictionary(uniqueKeysWithValues: primary.flatMap { event in event.sourceWordIDs.map { ($0, event) } })
        func folded(_ text: String) -> String {
            repeatSearch == .legacy ? text.lowercased().replacingOccurrences(of: "’", with: "'")
                : IndependentPhraseRetrieval.lexical(text)
        }
        var byText = [String: [Int]]()
        for i in words.indices { byText[folded(words[i].text), default: []].append(i) }
        let observations = transcript.filter { 0 <= $0.span.start && $0.span.start < $0.span.end && $0.span.end <= report.sampleCount }
            .sorted { $0.span.start < $1.span.start }

        if let waveform, detectRepetitions {
            let waveformDuration = Double(waveform.samples.count) / Double(max(1, waveform.sampleRate))
            guard (4000...16_000).contains(waveform.sampleRate),
                  abs(waveformDuration - Double(report.sampleCount) / Double(rate)) <= 0.05,
                  waveform.samples.allSatisfy(\.isFinite) else {
                throw PhoneticError.invalid("Repetition waveform and posteriors must share the song clock.")
            }
            // Search uncovered audio immediately before or after a recognised source.
            // No full-song pairwise similarity matrix is needed.
            for (index, event) in primary.enumerated() {
                if index.isMultiple(of: 32) { try Task.checkCancellation() }
                guard event.kind == .matched else { continue }
                let previous = index > 0 ? primary[index - 1].span.end : 0
                let next = index + 1 < primary.count ? primary[index + 1].span.start : report.sampleCount
                let left = SampleSpan(start: max(previous, event.span.start - rate), end: event.span.start)
                let right = SampleSpan(start: event.span.end, end: min(next, event.span.end + rate))
                let windows = [left, right].filter { $0.duration >= rate / 26 }
                if windows.isEmpty { continue }
                let frag = min(event.span.duration, min(rate * 6 / 100, max(rate * 4 / 100, event.span.duration / 2)))
                let prefix = SampleSpan(start: event.span.start, end: event.span.start + frag)
                let suffix = SampleSpan(start: event.span.end - frag, end: event.span.end)
                var seeds: [(SampleSpan, PerformedOccurrence.Unit)] = [(event.span, .word)]
                if frag >= rate / 28 { seeds += [(prefix, .fragment), (suffix, .fragment)] }
                for search in windows {
                    for (seed, unit) in seeds {
                        let matches = try waveform.matches(seed: seed, in: search, clock: report.sampleRate)
                        for match in matches.sorted(by: { $0.correlation > $1.correlation }) {
                            guard !events.contains(where: { overlap($0.span, match.span) > match.span.duration / 6 }) else { continue }
                            let echo = match.gain < 0.38
                            append(span: match.span, kind: echo ? .possibleEcho : .repeated, unit: unit,
                                   words: event.sourceWordIDs, text: unit == .word ? event.text : nil,
                                   parent: event.id, similarity: match.correlation)
                        }
                    }
                }
            }

            // A whole repeated line can be detected from two short interior
            // signatures with the same lag, even if ASR mistranscribed its text.
            for line in report.lyrics.lines where line.words.count >= 4 && repeatSearch == .legacy {
                try Task.checkCancellation()
                let aligned = line.words.compactMap { primaryByID[$0.id] }.filter { $0.kind == .matched }
                guard aligned.count * 3 >= line.words.count * 2,
                      let head = aligned.first, let tail = aligned.last,
                      tail.span.start > head.span.end,
                      tail.span.end - head.span.start <= rate * 8 else { continue }
                let headLength = min(rate * 8 / 100, head.span.duration)
                let tailLength = min(rate * 8 / 100, tail.span.duration)
                let endLimit = min(report.sampleCount, tail.span.end + rate * 10)
                let headSearch = SampleSpan(start: tail.span.end + rate / 4, end: endLimit)
                let headSeed = SampleSpan(start: head.span.start, end: head.span.start + headLength)
                guard headSearch.duration > headLength, headLength >= rate / 28, tailLength >= rate / 28 else { continue }
                let matches = try waveform.matches(seed: headSeed, in: headSearch, clock: report.sampleRate)
                let tailSeed = SampleSpan(start: tail.span.start, end: tail.span.start + tailLength)
                for match in matches where match.gain >= 0.38 {
                    let shift = match.span.start - headSeed.start
                    let tailSearch = SampleSpan(start: max(0, tailSeed.start + shift - rate / 80),
                                                end: min(report.sampleCount, tailSeed.end + shift + rate / 80))
                    guard let second = try waveform.matches(seed: tailSeed, in: tailSearch, clock: report.sampleRate).first,
                          second.gain >= 0.38 else { continue }
                    let end = tail.span.end + shift
                    guard end <= report.sampleCount, end > match.span.start else { continue }
                    let hull = SampleSpan(start: match.span.start, end: end)
                    // A primary crossing into the second occurrence is possible.
                    // Reject extensive unexplained collisions with other lines.
                    let ids = Set(line.words.map(\.id))
                    guard !primary.contains(where: {
                        overlap($0.span, hull) > rate / 7 && ids.isDisjoint(with: $0.sourceWordIDs)
                    }) else { continue }
                    append(span: hull, kind: .repeated, unit: .phrase, words: line.words.map(\.id),
                           text: line.words.map(\.text).joined(separator: " "), parent: head.id,
                           similarity: min(match.correlation, second.correlation))
                }
            }
        }

        var independent = [IndependentPhraseRetrieval.Hit]()
        if detectRepetitions, repeatSearch != .legacy {
            independent = try IndependentPhraseRetrieval.find(report: report, decisions: decisions,
                observations: observations, phoneEvidence: phoneEvidence, waveform: repeatSearch == .acoustic ? waveform : nil)
            for hit in independent {
                let parent = primary.first { event in
                    event.sourceWordIDs.first == hit.sourceIDs.first && overlap(event.span, hit.original) > 0
                }
                append(span: hit.span, kind: .repeated, unit: .phrase, words: hit.sourceIDs, text: hit.text,
                       parent: parent?.id, similarity: hit.similarity)
            }
        }
        if detectRepetitions && repeatSearch == .legacy {
            // ASR can propose a whole repeated phrase in a gap. Follow a
            // contiguous source phrase and corroborate its phones before linking.
            for index in observations.indices {
                if index.isMultiple(of: 32) { try Task.checkCancellation() }
                let heard = observations[index]
                guard heard.span.start >= 0, heard.span.end <= report.sampleCount,
                      !events.contains(where: { overlap($0.span, heard.span) > 0 }) else { continue }
                let starts = byText[folded(heard.text)] ?? []
                var matches = [(source: Int, count: Int, gain: Int, distance: Int64)]()
                for start in starts {
                    guard let basis = primaryByID[words[start].id] else { continue }
                    let distance = abs(basis.span.start - heard.span.start)
                    guard distance <= rate * 12 else { continue }
                    var count = 0, supportingWords = 0
                    while count < 12, index + count < observations.count, start + count < words.count {
                        let observation = observations[index + count]
                        let written = words[start + count]
                        guard folded(written.text) == folded(observation.text),
                              observation.span.start >= heard.span.start, observation.span.end <= report.sampleCount,
                              observation.span.start < observation.span.end,
                              observation.span.end - heard.span.start <= rate * 8,
                              !events.contains(where: { overlap($0.span, observation.span) > 0 }) else { break }
                        if let variant = report.pronunciations[start + count].variants.first {
                            let expected = variant.syllables.flatMap(\.phones).map(\.symbol)
                            let support = phoneEvidence.support(for: expected, in: observation.span)
                            if expected.count >= 2 && support.phones * 3 >= expected.count * 2 { supportingWords += 1 }
                        }
                        count += 1
                    }
                    if count >= 3, supportingWords >= max(2, count / 2) {
                        matches.append((start, count, supportingWords, distance))
                    }
                }
                let ranked = matches.sorted {
                    if $0.count != $1.count { return $0.count > $1.count }
                    if $0.gain != $1.gain { return $0.gain > $1.gain }
                    return $0.distance < $1.distance
                }
                if let best = ranked.first,
                   !ranked.dropFirst().contains(where: {
                       $0.count == best.count && $0.gain == best.gain && abs($0.distance - best.distance) < rate
                   }) {
                    let last = observations[index + best.count - 1]
                    let linked = words[best.source..<(best.source + best.count)]
                    append(span: SampleSpan(start: heard.span.start, end: last.span.end),
                           kind: .repeated, unit: .phrase, words: linked.map(\.id), text: linked.map(\.text).joined(separator: " "),
                           parent: primaryByID[linked.first!.id]?.id)
                }
            }
        }

        for (index, word) in observations.enumerated() {
            if index.isMultiple(of: 32) { try Task.checkCancellation() }
            guard 0 <= word.span.start, word.span.start < word.span.end, word.span.end <= report.sampleCount,
                  word.span.duration <= rate * 2, !word.text.isEmpty,
                  !independent.contains(where: { hit in overlap(hit.observed ?? hit.span, word.span) > word.span.duration / 5 }),
                  !events.contains(where: { overlap($0.span, word.span) > word.span.duration / 5 }) else { continue }
            let key = folded(word.text)
            let candidates: [(Int, PerformedOccurrence)] = (byText[key] ?? []).compactMap { i in
                guard let primary = primaryByID[words[i].id] else { return nil }
                return (i, primary)
            }
            let nearby = candidates.filter { abs($0.1.span.start - word.span.start) <= rate * 3 }
            let local = nearby.sorted {
                abs($0.1.span.start - word.span.start) < abs($1.1.span.start - word.span.start)
            }
            let range = SampleSpan(start: max(0, word.span.start - rate / 12),
                                   end: min(report.sampleCount, word.span.end + rate / 12))
            if detectRepetitions, repeatSearch == .legacy, let (i, source) = local.first,
               let variant = report.pronunciations[i].variants.first {
                let expected = variant.syllables.flatMap(\.phones).map(\.symbol)
                let support = phoneEvidence.support(for: expected, in: range)
                if expected.count >= 2, support.phones * 4 >= expected.count * 3 {
                    append(span: word.span, kind: .repeated, unit: .word,
                           words: source.sourceWordIDs, text: word.text, parent: source.id)
                }
            } else if byText[key] == nil, let phonemizer,
                      let candidate = LyricSource(word.text).words.first {
                let heard = try phonemizer.pronounce(candidate, language: "en-us")
                let expected = heard.first?.syllables.flatMap(\.phones).map(\.symbol) ?? []
                let support = phoneEvidence.support(for: expected, in: range)
                // Keep very short extra words unresolved. One or two spikes
                // can come from an adjacent sung word or a background voice.
                if expected.count >= 3, support.phones * 5 >= expected.count * 4,
                   support.gain >= Float(support.phones) * 1.25 {
                    append(span: word.span, kind: .added, unit: .word, text: word.text)
                }
            }
        }
        for item in report.unassigned where !events.contains(where: { overlap($0.span, item.span) > 0 }) {
            append(span: item.span, kind: .unidentified, unit: .acoustic)
        }
        return events.sorted {
            if $0.span.start != $1.span.start { return $0.span.start < $1.span.start }
            if $0.span.end != $1.span.end { return $0.span.end < $1.span.end }
            return $0.id < $1.id
        }
    }
}
