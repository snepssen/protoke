import Foundation

public struct SequenceAligner: Sendable {
    private struct Target {
        let label: Int?
        let anchor: TimingAnchor?
        let bounds: SampleSpan
    }

    // Keep at most 80 MB of backtracking storage, packing large songs.
    private let maxTraceBytes = 80_000_000
    private enum Step: UInt8 { case none, stay, fromGap, fromPhone, skip, finish }

    public init() {}

    public func align(
        lyrics: LyricSource, pronunciations: [PronouncedWord], evidence: AcousticEvidence,
        anchors: [String: TimingAnchor] = [:], locks: [String: SampleSpan] = [:], evidenceKey: String? = nil,
        windows: [String: SampleSpan] = [:], variants: [String: Int] = [:],
        progress: @Sendable (Double) -> Void = { _ in }
    ) throws -> PhoneticAlignment {
        try Task.checkCancellation()
        try evidence.validate()
        guard evidence.model.tokenKind == .phoneme else {
            throw PhoneticError.invalid("This alignment pass needs phoneme posteriors.")
        }
        let words = lyrics.words
        let wordIDs = words.map(\.id)
        guard pronunciations.map(\.wordID) == wordIDs,
              Set(locks.keys).isSubset(of: Set(wordIDs)),
              Set(anchors.keys).isSubset(of: Set(wordIDs)),
              Set(windows.keys).isSubset(of: Set(wordIDs)), Set(variants.keys).isSubset(of: Set(wordIDs)),
              windows.values.allSatisfy({ 0 <= $0.start && $0.start < $0.end && $0.end <= evidence.sampleCount }),
              pronunciations.allSatisfy({ item in
                  variants[item.wordID].map { item.variants.indices.contains($0) } ?? true
              }),
              anchors.values.allSatisfy({ (0...1).contains($0.weight) && (0..<evidence.sampleCount).contains($0.sample) })
        else { throw PhoneticError.invalid("Pronunciations or timing inputs do not match this lyric revision.") }

        var after = [Int64](repeating: evidence.sampleCount, count: words.count)
        var upper = evidence.sampleCount
        for index in words.indices.reversed() {
            if let lock = locks[words[index].id] {
                guard 0 <= lock.start, lock.start < lock.end, lock.end <= upper else {
                    throw PhoneticError.invalid("Locked words must be ordered and within the audio.")
                }
                upper = lock.start
            }
            after[index] = upper
        }

        let vocabulary = Dictionary(uniqueKeysWithValues: evidence.labels.enumerated().map { ($1, $0) })
        var targets = [Target]()
        var lower: Int64 = 0
        for index in words.indices {
            let word = words[index]
            let lock = locks[word.id]
            let window = windows[word.id]
            let bounds = lock ?? SampleSpan(start: max(lower, window?.start ?? 0),
                                            end: min(after[index], window?.end ?? evidence.sampleCount))
            let prepared = pronunciations[index].variants
            let preferred = variants[word.id] ?? 0
            let phones = prepared.indices.contains(preferred) ? prepared[preferred].syllables.flatMap(\.phones) : []
            for (phoneIndex, phone) in phones.enumerated() {
                let label = vocabulary[phone.symbol]
                targets.append(Target(label: label == evidence.blankIndex ? nil : label,
                                      anchor: phoneIndex == 0 ? anchors[word.id] : nil, bounds: bounds))
            }
            if let lock { lower = lock.end }
        }

        let (ranges, owners) = try decode(targets, evidence: evidence, progress: progress)
        var position = 0
        var wordIndex = 0
        let lines = lyrics.lines.map { line in
            LineAlignment(id: line.id, words: line.words.map { word in
                defer { wordIndex += 1 }
                let prepared = pronunciations[wordIndex].variants
                let preferred = variants[word.id] ?? 0
                let selected = prepared.indices.contains(preferred) ? prepared[preferred] : nil
                var review = [WordAlignment.ReviewReason]()
                if selected == nil { review.append(.noPronunciation) }
                if selected?.event != nil { review.append(.nonLexical) }
                if prepared.count > 1 { review.append(.competingPronunciations) }
                let syllables = (selected?.syllables ?? []).enumerated().map { syllableIndex, syllable in
                    let id = "\(word.id)/\(syllableIndex)"
                    let phones = syllable.phones.enumerated().map { phoneIndex, phone in
                        defer { position += 1 }
                        let label = targets[position].label
                        if label == nil { review.append(.unsupportedPhone) }
                        else if ranges[position] == nil { review.append(.missingPhone) }
                        let result = phoneResult(id: "\(id)/\(phoneIndex)", phone: phone, frames: ranges[position],
                                                 label: label, evidence: evidence)
                        if let score = result.recognitionScore, score < -1.6 { review.append(.weakRecognition) }
                        return result
                    }
                    return SyllableAlignment(id: id, phones: phones, nucleus: syllable.nucleus, stress: syllable.stress)
                }
                let lock = locks[word.id]
                let start = lock?.start ?? syllables.compactMap(\.span?.start).min()
                let shift = start.flatMap { start in anchors[word.id].map { start - $0.sample } }
                if let shift, abs(shift) >= Int64(evidence.sampleRate / 2) { review.append(.disagreesWithASR) }
                return WordAlignment(id: word.id, syllables: syllables, event: selected?.event, lockedSpan: lock,
                                     anchorShiftSamples: shift, review: review.reduce(into: []) {
                    if !$0.contains($1) { $0.append($1) }
                })
            })
        }
        let unassigned = try findUnassigned(owners, evidence: evidence)
        progress(1)
        return PhoneticAlignment(version: PhoneticAlignment.currentVersion, lyrics: lyrics, pronunciations: pronunciations,
                                 model: evidence.model, sampleRate: evidence.sampleRate, sampleCount: evidence.sampleCount,
                                 lines: lines, unassigned: unassigned, evidenceKey: evidenceKey)
    }

    private func decode(_ targets: [Target], evidence: AcousticEvidence,
                        progress: @Sendable (Double) -> Void) throws -> ([ClosedRange<Int>?], [Bool]) {
        let stateCount = targets.count * 2 + 1
        let frameCount = evidence.frameCount
        guard stateCount <= (maxTraceBytes * 2) / (frameCount + 1) else {
            throw PhoneticError.invalid("The search is too large for this pass. Try an excerpt.")
        }

        let unavailable = -Float.infinity
        let skipCost: Float = 5
        var previous = [Float](repeating: unavailable, count: stateCount)
        var current = previous
        var trace = AlignmentTrace(count: (frameCount + 1) * stateCount, byteBudget: maxTraceBytes)
        previous[0] = 0
        for index in targets.indices {
            let nextGap = 2 * index + 2
            previous[nextGap] = previous[nextGap - 2] - skipCost
            trace[nextGap] = Step.skip.rawValue
        }

        for frame in 0..<frameCount {
            if frame.isMultiple(of: 64) {
                try Task.checkCancellation()
                progress(0.9 * Double(frame) / Double(frameCount))
            }
            let row = (frame + 1) * stateCount
            let sample = evidence.span(for: frame)
            // Blank frames are cheap; unmatched vocal frames incur a cost but can be passed.
            let gapScore = max(evidence[frame, evidence.blankIndex], -2.25)
            current[0] = previous[0] + gapScore
            trace[row] = Step.stay.rawValue
            for index in targets.indices {
                let gap = index * 2
                let phone = gap + 1
                let target = targets[index]
                current[phone] = unavailable
                if let label = target.label, sample.start >= target.bounds.start, sample.end <= target.bounds.end {
                    var anchorBonus: Float = 0
                    if let anchor = target.anchor, anchor.weight > 0 {
                        let distance = Double(abs(sample.start - anchor.sample)) / Double(evidence.sampleRate)
                        anchorBonus = anchor.weight * Float(max(0, 1 - distance))
                    }
                    var best = previous[phone]
                    var step = Step.stay
                    let enter = previous[gap] + anchorBonus
                    if enter > best { best = enter; step = .fromGap }
                    if index > 0, label != targets[index - 1].label {
                        let direct = previous[phone - 2] + anchorBonus
                        if direct > best { best = direct; step = .fromPhone }
                    }
                    current[phone] = best + evidence[frame, label]
                    trace[row + phone] = step.rawValue
                }

                // Closing a phone into the gap consumes a frame. Adjacent copies of the
                // same label therefore need a separating blank or unexplained frame.
                let nextGap = gap + 2
                let wait = previous[nextGap] + gapScore
                let finish = previous[phone] + gapScore
                let skip = current[gap] - skipCost
                if finish > wait && finish >= skip {
                    current[nextGap] = finish
                    trace[row + nextGap] = Step.finish.rawValue
                } else if skip > wait {
                    current[nextGap] = skip
                    trace[row + nextGap] = Step.skip.rawValue
                } else {
                    current[nextGap] = wait
                    trace[row + nextGap] = Step.stay.rawValue
                }
            }
            swap(&previous, &current)
        }

        var frames = frameCount
        var state = stateCount - 1
        var terminalScore = previous[state]
        for index in targets.indices {
            let phone = 2 * index + 1
            let score = previous[phone] - Float(targets.count - index - 1) * skipCost
            if score > terminalScore {
                terminalScore = score
                state = phone
            }
        }
        var ranges = [ClosedRange<Int>?](repeating: nil, count: targets.count)
        var owners = [Bool](repeating: false, count: frameCount)
        while frames > 0 || state > 0 {
            if frames.isMultiple(of: 64) { try Task.checkCancellation() }
            let step = Step(rawValue: trace[frames * stateCount + state])
            if state.isMultiple(of: 2) {
                switch step {
                case .skip: state -= 2
                case .finish: state -= 1; frames -= 1
                default: frames -= 1
                }
            } else {
                let frame = frames - 1
                let index = state / 2
                ranges[index] = frame...(ranges[index]?.upperBound ?? frame)
                owners[frame] = true
                frames -= 1
                if step == .fromGap { state -= 1 }
                if step == .fromPhone { state -= 2 }
            }
        }
        return (ranges, owners)
    }

    private func phoneResult(id: String, phone: ExpectedPhone, frames: ClosedRange<Int>?, label: Int?,
                             evidence: AcousticEvidence) -> PhoneAlignment {
        guard let frames, let label else {
            return PhoneAlignment(id: id, expected: phone, span: nil, observed: nil, alternatives: [],
                                  recognitionScore: nil, boundaryResolutionSamples: nil)
        }
        let scores = evidence.labels.indices.map { index in
            frames.reduce(Float(0)) { $0 + evidence[$1, index] } / Float(frames.count)
        }
        let ranked = evidence.labels.indices.filter { $0 != evidence.blankIndex }.sorted {
            scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1]
        }
        return PhoneAlignment(id: id, expected: phone,
                              span: SampleSpan(start: evidence.span(for: frames.lowerBound).start,
                                               end: evidence.span(for: frames.upperBound).end),
                              observed: ranked.first.map { evidence.labels[$0] },
                              alternatives: ranked.dropFirst().prefix(2).map { evidence.labels[$0] },
                              recognitionScore: scores[label], boundaryResolutionSamples: evidence.frameHop)
    }

    private func findUnassigned(_ owners: [Bool], evidence: AcousticEvidence) throws -> [UnassignedVocalEvidence] {
        var result = [UnassignedVocalEvidence]()
        var start = 0
        var active: Int?
        for frame in 0...evidence.frameCount {
            if frame.isMultiple(of: 64) { try Task.checkCancellation() }
            var label: Int?
            if frame < evidence.frameCount, !owners[frame],
               let best = evidence.labels.indices.max(by: { evidence[frame, $0] < evidence[frame, $1] }),
               best != evidence.blankIndex, evidence[frame, best] > -0.5 {
                label = best
            }
            if label == active { continue }
            if let active, frame - start >= 2 {
                let span = SampleSpan(start: evidence.span(for: start).start, end: evidence.span(for: frame - 1).end)
                result.append(UnassignedVocalEvidence(span: span, label: evidence.labels[active], event: .unknown))
            }
            start = frame
            active = label
        }
        return result
    }
}

/// All decoder steps fit in four bits. Use bytes on smaller graphs so their
/// hot loop can continue to load and store each value directly.
struct AlignmentTrace {
    private let packed: Bool
    private var bytes: [UInt8]

    init(count: Int, byteBudget: Int) {
        packed = count > byteBudget
        bytes = [UInt8](repeating: 0, count: packed ? (count + 1) / 2 : count)
    }

    subscript(index: Int) -> UInt8 {
        get {
            if !packed { return bytes[index] }
            let shift = (index & 1) * 4
            return (bytes[index / 2] >> shift) & 0x0F
        }
        set {
            if !packed {
                bytes[index] = newValue
                return
            }
            let shift = (index & 1) * 4
            let location = index / 2
            bytes[location] = (bytes[location] & ~(0x0F << shift)) | (newValue << shift)
        }
    }
}
