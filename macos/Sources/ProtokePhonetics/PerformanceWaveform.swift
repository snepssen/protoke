import Foundation

/// A low-rate, mono, sample-aligned view used to propose digital chop repeats.
public struct PerformanceWaveform: Sendable {
    public let samples: [Float]
    public let sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    struct Match {
        let span: SampleSpan
        let correlation: Float
        let gain: Float
    }

    struct FingerprintIndex {
        let hop: Int
        let sampleRate: Int
        let codes: [Int]
        let positions: [Int: [Int]]

        func locations(of start: Int64, clock: Int) -> [Int64] {
            let frame = Int((Double(start) * Double(sampleRate) / Double(clock * hop)).rounded())
            guard codes.indices.contains(frame), codes[frame] >= 0 else { return [] }
            let code = codes[frame]
            var nearest = [code]
            for shift in stride(from: 0, to: 12, by: 2) {
                let bucket = (code >> shift) & 3
                if bucket > 0 { nearest.append(code - (1 << shift)) }
                if bucket < 3 { nearest.append(code + (1 << shift)) }
            }
            var hits = [Int]()
            for key in nearest {
                guard let candidates = positions[key], candidates.count <= 160 else { continue }
                hits.append(contentsOf: candidates)
                if hits.count >= 640 { break }
            }
            return hits.sorted().map { Int64((Double($0 * hop) * Double(clock) / Double(sampleRate)).rounded()) }
        }
    }

    func fingerprintIndex() throws -> FingerprintIndex {
        // A 4 ms index over short energy shapes. Detailed waveform verification is
        // reserved for a bounded set of peaks sharing one of the coarse shapes.
        let hop = max(1, sampleRate / 250)
        var energy = [Double]()
        energy.reserveCapacity(samples.count / hop)
        for i in stride(from: 0, to: max(0, samples.count - hop + 1), by: hop) {
            if (i / hop).isMultiple(of: 512) { try Task.checkCancellation() }
            let sum = samples[i..<(i + hop)].reduce(0.0) { $0 + Double($1 * $1) }
            energy.append(sum / Double(hop))
        }
        let count = max(0, energy.count - 18)
        var codes = [Int](repeating: -1, count: count)
        var positions = [Int: [Int]]()
        for start in 0..<count {
            if start.isMultiple(of: 512) { try Task.checkCancellation() }
            var code = 0, minimum = Double.infinity, maximum = 0.0
            for step in 0..<6 {
                let i = start + step * 3
                let a = energy[i] + energy[i + 1], b = energy[i + 2] + energy[i + 3]
                let ratio = (b + 0.0000001) / (a + 0.0000001)
                code |= (ratio < 0.55 ? 0 : ratio < 1 ? 1 : ratio < 1.8 ? 2 : 3) << (step * 2)
                minimum = min(minimum, a, b)
                maximum = max(maximum, a, b)
            }
            guard maximum > 0.00008, maximum > minimum * 4 else { continue }
            codes[start] = code
            if (positions[code]?.count ?? 0) <= 160 { positions[code, default: []].append(start) }
        }
        return FingerprintIndex(hop: hop, sampleRate: sampleRate, codes: codes, positions: positions)
    }

    func hasAbruptRelease(near span: SampleSpan, clock: Int) -> Bool {
        guard (4000...16000).contains(sampleRate) else { return false }
        let edge = Int((Double(span.end) / Double(clock) * Double(sampleRate)).rounded())
        let near = max(sampleRate / 20, edge - sampleRate / 100)
        let far = min(samples.count - sampleRate / 20, edge + sampleRate * 12 / 100)
        guard near <= far else { return false }
        let step = max(1, sampleRate / 500)
        let short = sampleRate / 125
        func power(_ a: Int, _ b: Int) -> Float {
            samples[a..<b].reduce(0) { $0 + $1 * $1 } / Float(b - a)
        }
        return stride(from: near, through: far, by: step).contains { i in
            let before = power(i - short, i)
            let after = power(i + step, i + step + short)
            let tail = power(i + step + short, i + sampleRate * 35 / 1000)
            return before >= 0.0016 && after < before * 0.016 && tail < before * 0.035
        }
    }

    func voicedContinuity(in span: SampleSpan, clock: Int) -> Float? {
        guard (4000...16000).contains(sampleRate) else { return nil }
        let ratio = Double(sampleRate) / Double(clock)
        let from = Int((Double(span.start) * ratio).rounded())
        let through = Int((Double(span.end) * ratio).rounded())
        let size = sampleRate / 36, step = sampleRate / 100
        let minLag = max(3, sampleRate / 460), maxLag = sampleRate / 65
        guard from >= 0, through <= samples.count, through - from >= size else { return nil }
        var frames = 0, voiced = 0
        for start in stride(from: from, through: through - size, by: step) {
            frames += 1
            var best: Float = 0
            for lag in stride(from: minLag, through: maxLag, by: 2) {
                var dot: Float = 0, aa: Float = 0, bb: Float = 0
                for i in stride(from: start, to: start + size - lag, by: 2) {
                    let a = samples[i], b = samples[i + lag]
                    aa += a * a
                    bb += b * b
                    dot += a * b
                }
                if aa > 0.0004 && bb > 0.0004 { best = max(best, dot / sqrt(aa * bb)) }
            }
            if best >= 0.72 { voiced += 1 }
        }
        return frames > 0 ? Float(voiced) / Float(frames) : nil
    }

    func matches(seed: SampleSpan, in search: SampleSpan, clock: Int) throws -> [Match] {
        let ratio = Double(sampleRate) / Double(clock)
        let offset = Int((Double(seed.start) * ratio).rounded())
        let length = Int((Double(seed.duration) * ratio).rounded())
        let lo = max(0, Int((Double(search.start) * ratio).rounded(.up)))
        let hi = min(samples.count, Int((Double(search.end) * ratio).rounded(.down))) - length
        guard length >= sampleRate / 28, length <= sampleRate * 3 / 2,
              offset >= 0, offset + length <= samples.count, lo <= hi else { return [] }

        // Match changes in the signal to suppress DC and very smooth tails.
        var signature = [Float]()
        signature.reserveCapacity(length - 1)
        for i in offset..<(offset + length - 1) { signature.append(samples[i + 1] - samples[i]) }
        let energy = signature.reduce(Float(0)) { $0 + $1 * $1 }
        guard energy > Float(signature.count) * 0.00000004 else { return [] }
        let sparse = stride(from: 0, to: signature.count, by: max(4, signature.count / 42)).map { $0 }
        let sparseEnergy = sparse.reduce(Float(0)) { $0 + signature[$1] * signature[$1] }

        func quick(_ position: Int) -> Float {
            var dot: Float = 0, targetEnergy: Float = 0
            for i in sparse {
                let value = samples[position + i + 1] - samples[position + i]
                dot += signature[i] * value
                targetEnergy += value * value
            }
            return targetEnergy > 0 && sparseEnergy > 0 ? dot / sqrt(sparseEnergy * targetEnergy) : 0
        }

        func verify(_ position: Int, phase: Float) -> (Float, Float) {
            var dot: Float = 0, targetEnergy: Float = 0
            for i in signature.indices {
                let at = position + i
                let first = samples[at + 1] - samples[at]
                let second = phase > 0 && at + 2 < samples.count ? samples[at + 2] - samples[at + 1] : first
                let value = first + phase * (second - first)
                dot += signature[i] * value
                targetEnergy += value * value
            }
            guard targetEnergy > 0 else { return (0, 0) }
            return (min(1, dot / sqrt(energy * targetEnergy)), sqrt(targetEnergy / energy))
        }
        var possible = [(position: Int, score: Float)]()
        for position in stride(from: lo, through: hi, by: 2) {
            if position.isMultiple(of: 512) { try Task.checkCancellation() }
            let score = quick(position)
            if score >= 0.75 { possible.append((position, score)) }
        }
        // Verify a small number of distinct peaks. Very close peaks can be
        // alternative phases of the same voiced fragment.
        var tested = [Int]()
        var matches = [Match]()
        for candidate in possible.sorted(by: { $0.score == $1.score ? $0.position < $1.position : $0.score > $1.score }) {
            if tested.contains(where: { abs($0 - candidate.position) < length / 3 }) { continue }
            if tested.count >= 12 { break }
            tested.append(candidate.position)
            let nearby = max(lo, candidate.position - 2)...min(hi, candidate.position + 2)
            let scored = nearby.flatMap { position in
                [Float(0), 0.5].map { (position, verify(position, phase: $0)) }
            }
            guard let (position, (similarity, gain)) = scored.max(by: { $0.1.0 < $1.1.0 }),
                  similarity >= 0.935, (0.09...3.0).contains(gain) else { continue }
            let begin = Int64((Double(position) / ratio).rounded())
            let end = Int64((Double(position + length) / ratio).rounded())
            matches.append(Match(span: SampleSpan(start: begin, end: end), correlation: similarity, gain: gain))
        }
        return matches
    }
}
