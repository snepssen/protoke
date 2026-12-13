import Foundation

/// A bounded graph over candidate word occurrences. The existing CTC decoder
/// supplies acoustic candidates; the outer graph selects coherent ranges and may abstain.
public struct PerformanceAligner: Sendable {
    public enum RepeatSearch: String, Sendable { case legacy, transcript, acoustic }

    private struct WordContext {
        var asrSpan: SampleSpan?
        var asrSample: Int64?
        var corroborated = false
        var boundedByPair = false
        var window: SampleSpan?
        var variantIndex: Int?
        var noRoomBetweenAnchors = false
    }

    private struct Choice {
        let candidate: PerformanceCandidate
        let score: Float
    }

    public init() {}

    public func align(
        lyrics: LyricSource, pronunciations: [PronouncedWord], evidence: AcousticEvidence,
        anchors: [String: TimingAnchor] = [:], locks: [String: SampleSpan] = [:],
        transcript: [ObservedTranscriptWord] = [], phonemizer: (any Phonemizer)? = nil,
        waveform: PerformanceWaveform? = nil, evidenceKey: String? = nil,
        mode: PerformanceReconstruction.Mode = .hybrid, improvedDisplacement: Bool = false,
        repeatSearch: RepeatSearch = .legacy, missingSuggestions: Bool = false,
        progress: @Sendable (Double) -> Void = { _ in }
    ) throws -> PhoneticAlignment {
        let decoder = SequenceAligner()
        let global = try decoder.align(lyrics: lyrics, pronunciations: pronunciations, evidence: evidence,
                                       anchors: anchors, locks: locks, evidenceKey: evidenceKey) { progress($0 * 0.40) }
        guard evidence.sampleCount <= Int64(evidence.sampleRate) * 3600 else {
            throw PhoneticError.invalid("Use an excerpt of at most one hour for performance reconstruction.")
        }
        let words = lyrics.words
        let rate = Int64(evidence.sampleRate)
        let phones = OrderedPhoneEvidence(evidence)
        let globals = global.lines.flatMap(\.words)
        let contexts = try makeContexts(pronunciations, anchors: anchors, locks: locks, coarse: globals,
                                        phones: phones, useRegions: mode.useRegions)
        let windows = Dictionary(uniqueKeysWithValues: zip(words, contexts).compactMap { word, context in
            context.window.map { (word.id, $0) }
        })
        let variants = Dictionary(uniqueKeysWithValues: zip(words, contexts).compactMap { word, context in
            context.variantIndex.map { (word.id, $0) }
        })
        let secondary = windows.isEmpty && variants.isEmpty ? nil : try decoder.align(
            lyrics: lyrics, pronunciations: pronunciations, evidence: evidence, anchors: anchors,
            locks: locks, evidenceKey: evidenceKey, windows: windows, variants: variants) {
                progress(0.40 + 0.40 * $0)
            }
        let regional = secondary?.lines.flatMap(\.words)
        var candidateRows = [[PerformanceCandidate]]()
        var offered = [[Choice]]()
        var eligible = [[Choice]]()
        var lockedUntil: Int64 = 0
        let upcomingLocks = lockEnds(words: words, locks: locks, duration: evidence.sampleCount)
        for i in words.indices {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            let word = words[i], context = contexts[i]
            if let lock = locks[word.id] {
                let candidate = makeCandidate(globals[i], path: .manual, index: variants[word.id] ?? 0,
                                              context: context, rate: rate, improvedDisplacement: improvedDisplacement, override: lock)!
                candidateRows.append([candidate])
                offered.append([Choice(candidate: candidate, score: 0)])
                eligible.append([Choice(candidate: candidate, score: 0)])
                lockedUntil = lock.end
                continue
            }
            var candidates = [PerformanceCandidate]()
            if let candidate = makeCandidate(globals[i], path: .global, index: 0, context: context, rate: rate,
                                             improvedDisplacement: improvedDisplacement) {
                candidates.append(candidate)
            }
            if let region = regional?[i],
               let candidate = makeCandidate(region, path: .regional, index: variants[word.id] ?? 0,
                                             context: context, rate: rate, improvedDisplacement: improvedDisplacement),
               candidate.span != candidates.first?.span || candidate.pronunciationIndex != candidates.first?.pronunciationIndex {
                candidates.append(candidate)
            }
            if let span = context.asrSpan {
                candidates.append(PerformanceCandidate(path: .asr, span: span, pronunciationIndex: nil,
                                                       presentPhones: 0, expectedPhones: 0, meanLogPosterior: nil,
                                                       durationSamples: span.duration, largestInterphoneGapSamples: nil,
                                                       displacementFromAnchor: 0,
                                                       structuralScore: context.corroborated ? 1.15 : 0))
            }
            let extra = missingSuggestions && context.asrSample == nil
                ? try retrieve(pronunciations[i], in: context.window, acoustic: phones,
                               low: lockedUntil, high: upcomingLocks[i], excluding: candidates) : []
            candidateRows.append(candidates + extra)
            let inLockBounds = candidates.filter { $0.span.start >= lockedUntil && $0.span.end <= upcomingLocks[i] }
            offered.append(inLockBounds.compactMap { candidate in
                guard candidate.path != .asr, candidate.structuralScore > 0, !context.noRoomBetweenAnchors else { return nil }
                if context.boundedByPair, context.asrSample == nil, candidate.presentPhones * 2 < candidate.expectedPhones {
                    return nil
                }
                if let window = context.window, context.corroborated || context.boundedByPair,
                   candidate.span.start < window.start || candidate.span.end > window.end { return nil }
                return Choice(candidate: candidate, score: candidate.structuralScore)
            })
            eligible.append(inLockBounds.compactMap { candidate in
                if candidate.path == .asr {
                    return context.corroborated ? Choice(candidate: candidate, score: candidate.structuralScore) : nil
                }
                let coverage = Float(candidate.presentPhones) / Float(max(1, candidate.expectedPhones))
                let connected = (candidate.largestInterphoneGapSamples ?? 0) <= rate * 45 / 100
                let supported = coverage >= 0.67 && connected && (candidate.meanLogPosterior ?? -.infinity) >= -1.65
                guard supported, !context.noRoomBetweenAnchors else { return nil }
                if let drift = candidate.displacementFromAnchor, context.corroborated, abs(drift) <= rate * 28 / 100 {
                    return Choice(candidate: candidate, score: 2 + candidate.structuralScore)
                }
                if context.asrSample == nil, context.boundedByPair, let window = context.window,
                   window.duration <= rate * 5 / 2, candidate.span.start >= window.start,
                   candidate.span.end <= window.end, coverage >= 0.8, (candidate.meanLogPosterior ?? -.infinity) >= -1.1 {
                    return Choice(candidate: candidate, score: 1 + candidate.structuralScore)
                }
                return nil
            })
        }
        let proposed = try bestPath(offered, words: words, locks: locks)
        let selected = try bestPath(eligible, words: words, locks: locks)
        var decisions = [PerformanceDecision]()
        for i in words.indices {
            let context = contexts[i]
            let proposal = proposed[i]
            var accepted = selected[i]
            let possible = offered[i].map(\.candidate)
            let ambiguous = possible.contains { other in
                guard let proposal else { return false }
                let displaced = abs(proposal.span.start - other.span.start) > rate * 4 / 10
                return displaced && abs(proposal.structuralScore - other.structuralScore) < 0.38
            }
            var reasons = [PerformanceDecision.Reason]()
            if context.corroborated { reasons.append(.corroboratedAnchor) }
            if context.boundedByPair { reasons.append(.boundedByAnchors) }
            if context.variantIndex != nil { reasons.append(.pronunciationAlternative) }
            if ambiguous {
                reasons.append(.competingLocations)
                if accepted?.path != .asr && accepted?.path != .manual && !context.corroborated { accepted = nil }
            }
            if candidateRows[i].allSatisfy({ $0.path == .asr }) { reasons.append(.noAcousticCandidate) }
            if (proposal?.presentPhones ?? 0) < (proposal?.expectedPhones ?? 0) { reasons.append(.weakPhones) }
            if let window = context.window,
               candidateRows[i].contains(where: { $0.path == .global && ($0.span.start < window.start || $0.span.end > window.end) }) {
                reasons.append(.outsideAnchorWindow)
            }
            if proposal == nil && !offered[i].isEmpty { reasons.append(.neighbouringConflict) }
            if accepted?.path == .asr { reasons.append(.asrFallback) }
            if accepted?.path == .manual { reasons.append(.manualLock) }
            let status: PerformanceDecision.Status
            if ambiguous { status = .ambiguous }
            else if let proposal {
                if proposal.presentPhones >= proposal.expectedPhones { status = .matched }
                else if repeatSearch == .legacy && !improvedDisplacement { status = .partial }
                else {
                    let evidenceWord = proposal.path == .regional ? regional?[i] : globals[i]
                    let wordPhones = evidenceWord?.syllables.flatMap(\.phones) ?? []
                    let prefix = wordPhones.prefix(while: { $0.span != nil }).count
                    let cutsBeforeFinal = prefix >= 2 && prefix == proposal.presentPhones && prefix < wordPhones.count
                    let cut = context.corroborated && cutsBeforeFinal && (proposal.meanLogPosterior ?? -.infinity) >= -0.75
                        && waveform?.hasAbruptRelease(near: proposal.span, clock: evidence.sampleRate) == true
                    status = cut ? .suspectedTruncation : .incompleteRecognition
                }
            }
            else if context.boundedByPair && context.asrSample == nil { status = .omissionCandidate }
            else { status = .unresolved }
            decisions.append(PerformanceDecision(id: words[i].id, status: status, originalASR: context.asrSpan,
                                                  anchorCorroborated: context.corroborated, window: context.window,
                                                  candidates: candidateRows[i], proposed: proposal,
                                                  accepted: accepted, reasons: reasons))
        }

        // Preserve the lyric-shaped view for the current editor. Occurrences and
        // accepted timings are explicit in the independent performance layer.
        var result = secondary ?? global
        let occurrences = try PerformanceOccurrences.reconstruct(
            report: result, decisions: decisions, transcript: transcript, phonemizer: phonemizer,
            phoneEvidence: phones, waveform: waveform, detectRepetitions: mode.useRepetitions, repeatSearch: repeatSearch)
        result.performance = PerformanceReconstruction(mode: mode, words: decisions, events: occurrences)
        progress(1)
        return result
    }

    private func retrieve(_ word: PronouncedWord, in window: SampleSpan?, acoustic: OrderedPhoneEvidence,
                          low: Int64, high: Int64, excluding existing: [PerformanceCandidate]) throws -> [PerformanceCandidate] {
        let evidence = acoustic.evidence, rate = Int64(evidence.sampleRate)
        let frame = Int64(evidence.frameHop)
        guard let window, window.start < window.end, window.duration <= rate * 8 else { return [] }
        var candidates = [PerformanceCandidate]()
        for (index, variant) in word.variants.prefix(3).enumerated() {
            let phones = variant.syllables.flatMap(\.phones).map(\.symbol)
            guard phones.count >= 2 else { continue }
            let width = min(rate * 6 / 5, max(rate * 44 / 100, Int64(phones.count) * rate / 10))
            let step = max(1, Int(rate / 8))
            for start in stride(from: max(window.start, low), to: min(window.end, high), by: step) {
                try Task.checkCancellation()
                let clip = SampleSpan(start: start, end: min(start + width, window.end, high))
                let support = acoustic.support(for: phones, in: clip)
                guard support.phones >= 2 && support.phones * 3 >= phones.count * 2,
                      support.gain / Float(support.phones) >= 1.18,
                      let first = support.first, let last = support.last else { continue }
                let span = SampleSpan(start: evidence.firstFrameSample + Int64(first) * frame,
                                      end: min(clip.end, evidence.firstFrameSample + Int64(last + 1) * frame))
                guard span.duration >= rate * 6 / 100 else { continue }
                let mean = support.gain / Float(support.phones) - 2.3
                let ranking = support.score - Float(span.duration) / Float(rate)
                let candidate = PerformanceCandidate(path: .retrieval, span: span, pronunciationIndex: index,
                    presentPhones: support.phones, expectedPhones: phones.count, meanLogPosterior: mean,
                    durationSamples: span.duration, largestInterphoneGapSamples: nil, displacementFromAnchor: nil,
                    structuralScore: ranking)
                candidates.append(candidate)
            }
        }
        var result = [PerformanceCandidate]()
        for candidate in candidates.sorted(by: {
            $0.structuralScore == $1.structuralScore ? $0.span.start < $1.span.start : $0.structuralScore > $1.structuralScore
        }) {
            if (existing + result).contains(where: { abs($0.span.start - candidate.span.start) < rate * 14 / 100 }) { continue }
            result.append(candidate)
            if result.count == 3 { break }
        }
        return result
    }

    private func lockEnds(words: [LyricSource.Word], locks: [String: SampleSpan], duration: Int64) -> [Int64] {
        var earliest = duration
        var result = [Int64](repeating: duration, count: words.count)
        for i in words.indices.reversed() {
            if let lock = locks[words[i].id] { earliest = lock.start }
            result[i] = earliest
        }
        return result
    }

    private func makeContexts(_ pronunciations: [PronouncedWord], anchors: [String: TimingAnchor],
                              locks: [String: SampleSpan], coarse: [WordAlignment],
                              phones: OrderedPhoneEvidence, useRegions: Bool) throws -> [WordContext] {
        let rate = Int64(phones.evidence.sampleRate), duration = phones.evidence.sampleCount
        func window(_ start: Int64, _ end: Int64) -> SampleSpan {
            SampleSpan(start: max(0, start), end: min(duration, end))
        }
        func symbols(_ variant: Pronunciation) -> [String] {
            variant.syllables.flatMap(\.phones).map(\.symbol)
        }
        var supported = [Bool](repeating: false, count: pronunciations.count)
        var result = [WordContext](repeating: WordContext(), count: pronunciations.count)
        for i in pronunciations.indices {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            let word = pronunciations[i]
            let anchor = anchors[word.id].flatMap { $0.weight >= 0.35 ? $0 : nil }
            let right = anchor.map { timing in
                timing.endSample.flatMap { timing.sample < $0 && $0 <= duration ? $0 : nil }
            } ?? nil
            let candidateWindow: SampleSpan?
            if let anchor {
                result[i].asrSample = anchor.sample
                result[i].asrSpan = right.map { SampleSpan(start: anchor.sample, end: $0) }
                candidateWindow = window(anchor.sample - rate * 35 / 100,
                                         min(anchor.sample + rate * 3 / 2, (right ?? anchor.sample + rate / 3) + rate / 5))
            } else if let coarse = coarse[i].span {
                candidateWindow = window(coarse.start - rate / 4, min(coarse.start + rate * 3 / 2, coarse.end + rate / 4))
            } else {
                candidateWindow = nil
            }
            guard let candidateWindow, let first = word.variants.first else { continue }
            var expected = symbols(first)
            var best = phones.support(for: expected, in: candidateWindow)
            for (index, variant) in word.variants.enumerated().dropFirst() {
                let alternative = symbols(variant)
                let support = phones.support(for: alternative, in: candidateWindow)
                let normalization = Float(max(expected.count, alternative.count))
                if normalization > 0, support.score - best.score > 0.25 * normalization,
                   support.phones * 3 >= alternative.count * 2 {
                    result[i].variantIndex = index
                    expected = alternative
                    best = support
                }
            }
            supported[i] = anchor != nil && best.phones >= min(2, max(1, expected.count))
                && best.phones * 2 >= expected.count
                && best.gain >= Float(best.phones) * 0.65
        }

        // A single plausible phone sequence can occur by accident, especially
        // in a chorus. Promote a hint only with a nearby, ordered corroborator.
        var pivots = [Int]()
        var last: Int64 = -1
        for i in result.indices {
            if let lock = locks[pronunciations[i].wordID], lock.start > last {
                pivots.append(i)
                last = lock.start
                continue
            }
            guard supported[i], let sample = result[i].asrSample, sample > last else { continue }
            let nearby = max(0, i - 3)..<min(i + 4, result.count)
            guard nearby.contains(where: { j in
                guard i != j, supported[j], let other = result[j].asrSample else { return false }
                let distance = i < j ? other - sample : sample - other
                return 0 < distance && distance <= rate * 4
            }) else { continue }
            result[i].corroborated = true
            pivots.append(i)
            last = sample
        }
        guard useRegions else { return result }
        var pivotIndex = 0
        func pivotSample(_ index: Int) -> Int64? {
            locks[pronunciations[index].wordID]?.start ?? result[index].asrSample
        }
        for i in result.indices {
            while pivotIndex < pivots.count && pivots[pivotIndex] < i { pivotIndex += 1 }
            if result[i].corroborated, let at = result[i].asrSample {
                let end = result[i].asrSpan?.end ?? at + rate * 3 / 5
                result[i].window = window(at - rate * 55 / 100, max(at + rate, end + rate * 45 / 100))
            } else if pivotIndex > 0, pivotIndex < pivots.count, pivots[pivotIndex] > i,
                      let left = pivotSample(pivots[pivotIndex - 1]), let right = pivotSample(pivots[pivotIndex]),
                      right > left, right - left <= rate * 12 {
                let earlier = pivots[pivotIndex - 1]
                let later = pivots[pivotIndex]
                let precedingEnd = locks[pronunciations[earlier].wordID]?.end
                    ?? result[earlier].asrSpan?.end
                let start = precedingEnd.map { $0 - rate / 7 } ?? left - rate / 10
                let end = right + rate / 8
                if start < end {
                    result[i].window = window(start, end)
                } else {
                    result[i].noRoomBetweenAnchors = true
                }
                if earlier + 1 == i, i + 1 == later, let precedingEnd, right <= precedingEnd,
                   result[i].asrSample == nil {
                    result[i].noRoomBetweenAnchors = true
                }
                result[i].boundedByPair = true
            }
        }
        return result
    }

    private func makeCandidate(_ word: WordAlignment, path: PerformanceCandidate.Path, index: Int,
                               context: WordContext, rate: Int64, improvedDisplacement: Bool,
                               override: SampleSpan? = nil) -> PerformanceCandidate? {
        guard let span = override ?? word.span else { return nil }
        let phones = word.syllables.flatMap(\.phones)
        let recognised = phones.compactMap(\.recognitionScore)
        let average = recognised.isEmpty ? nil : recognised.reduce(0, +) / Float(recognised.count)
        let drift = context.asrSample.map { span.start - $0 }
        let acoustic = (average ?? -6) + 2.45
        let coverage = Float(recognised.count) / Float(max(1, phones.count))
        let placed = phones.compactMap(\.span)
        let gap = zip(placed, placed.dropFirst()).map { max(0, $1.start - $0.end) }.max() ?? 0
        var score = acoustic + coverage - 0.35
        // Long inter-phone blank runs can connect unrelated syllables. Keep
        // them in the candidate trace, with a penalty separate from a held phone.
        score -= min(4, max(0, Float(gap) / Float(rate) - 0.25) * 2.5)
        if let drift, improvedDisplacement {
            let distance = Float(abs(drift)) / Float(rate)
            let strength: Float = context.corroborated ? 1 : 0.26
            score += strength * (1.3 - log1p(distance / 0.12) * 1.15)
        } else if let drift, context.corroborated {
            let distance = Float(abs(drift)) / Float(rate)
            score += max(-5, 1.45 - distance * 3)
        }
        if path == .regional { score += 0.18 }
        return PerformanceCandidate(path: path, span: span, pronunciationIndex: phones.isEmpty ? nil : index,
                                    presentPhones: recognised.count, expectedPhones: phones.count,
                                    meanLogPosterior: average, durationSamples: span.duration, largestInterphoneGapSamples: gap,
                                    displacementFromAnchor: drift, structuralScore: score,
                                    onsetLogPosterior: phones.first?.recognitionScore,
                                    offsetLogPosterior: phones.last?.recognitionScore)
    }

    private struct Beam {
        let end: Int64
        let score: Float
        let node: Int
    }

    private struct Trace {
        let candidate: PerformanceCandidate?
        let previous: Int
    }

    private func bestPath(_ options: [[Choice]], words: [LyricSource.Word],
                          locks: [String: SampleSpan]) throws -> [PerformanceCandidate?] {
        var beam = [Beam(end: 0, score: 0, node: -1)]
        var trace = [Trace]()
        for i in options.indices {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            var next = [Beam]()
            for state in beam {
                if locks[words[i].id] == nil {
                    trace.append(Trace(candidate: nil, previous: state.node))
                    next.append(Beam(end: state.end, score: state.score, node: trace.count - 1))
                }
                for option in options[i] where option.candidate.span.start >= state.end {
                    trace.append(Trace(candidate: option.candidate, previous: state.node))
                    next.append(Beam(end: option.candidate.span.end, score: state.score + option.score, node: trace.count - 1))
                }
            }
            var endpoints = Set<Int64>()
            beam = Array(next.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                if a.end != b.end { return a.end < b.end }
                return a.node < b.node
            }.filter { endpoints.insert($0.end).inserted }.prefix(12))
        }
        var choices = [PerformanceCandidate?]()
        var node = beam.first?.node ?? -1
        while node >= 0 {
            choices.append(trace[node].candidate)
            node = trace[node].previous
        }
        guard choices.count == options.count else { throw PhoneticError.invalid("The manual locks cannot be reconciled in order.") }
        return choices.reversed()
    }
}
