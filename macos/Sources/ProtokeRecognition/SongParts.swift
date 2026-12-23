import Foundation

/// Cuts a long song at quiet points, as `transcribe/audio.py` does.
enum SongParts {
    static func ranges(_ samples: [Float], rate: Int = NemoFeatures.sampleRate, target: Double = 110, maximum: Double = 150) -> [Range<Int>] {
        let bounds = [0] + cuts(samples, rate: rate, target: target, maximum: maximum) + [samples.count]
        return zip(bounds, bounds.dropFirst()).filter { $1 > $0 }.map { $0..<$1 }
    }

    static func cuts(_ samples: [Float], rate: Int, target: Double, maximum: Double) -> [Int] {
        let total = samples.count, longest = Int(maximum * Double(rate)), usual = Int(target * Double(rate))
        guard total > longest else { return [] }
        let window = max(1, Int(Double(rate) * 0.05))
        let levels = samples.withUnsafeBufferPointer { samples in
            stride(from: 0, to: total - window + 1, by: window).map { start -> Double in
                var sum = 0.0
                for i in start..<start + window { sum += Double(samples[i]) * Double(samples[i]) }
                return (sum / Double(window)).squareRoot()
            }
        }
        guard !levels.isEmpty else { return [] }
        var cuts = [Int](), cursor = 0
        while total - cursor > longest {
            let low = (cursor + usual / 2) / window, high = min(levels.count - 1, (cursor + longest) / window)
            var cut = cursor + usual
            if high > low {
                var quietest = low
                for i in low...high where levels[i] < levels[quietest] { quietest = i }
                cut = quietest * window
            }
            cut = max(cursor + window, min(cut, total - window))
            cuts.append(cut)
            cursor = cut
        }
        return cuts
    }
}
