import Foundation

/// Character log-posteriors of a CTC model on the master clock: `frames × labels`, row-major.
/// Platform-neutral: no Apple frameworks, so the Linux and future Windows ports can share it.
public struct CharacterPosteriors: Sendable {
    public let logProbs: [Float]
    public let frames: Int
    public let labels: [String?]
    public let blank: Int
    public let separator: Int?
    /// Master time of frame 0's start and the frame hop, in seconds.
    public let origin: Double
    public let hop: Double

    public init(logProbs: [Float], frames: Int, labels: [String?], blank: Int, separator: Int?, origin: Double, hop: Double) {
        precondition(logProbs.count == frames * labels.count)
        self.logProbs = logProbs
        self.frames = frames
        self.labels = labels
        self.blank = blank
        self.separator = separator
        self.origin = origin
        self.hop = hop
    }

    @inline(__always) public func value(_ t: Int, _ label: Int) -> Float { logProbs[t * labels.count + label] }

    /// Blank or separator, whichever is likelier, per frame.
    public func background(_ t: Int) -> Float {
        let b = value(t, blank)
        guard let separator else { return b }
        return max(b, value(t, separator))
    }

    public func argmax(_ t: Int) -> (Int, Float) {
        let row = t * labels.count
        var best = 0
        var value = logProbs[row]
        for k in 1..<labels.count where logProbs[row + k] > value {
            value = logProbs[row + k]
            best = k
        }
        return (best, value)
    }

    /// Frame range covering `[start, end]` seconds with 100 ms padding, as in the research oracle.
    public func window(_ start: Double, _ end: Double, pad: Double = 0.1) -> Range<Int> {
        let a = max(0, Int((start - pad - origin) / hop))
        let b = min(frames, Int((end + pad - origin) / hop) + 1)
        return a..<max(a, b)
    }

    /// Label indices spelling `text` after NFKC, lowercase and removal of non-word characters.
    public func sequence(_ text: String) -> [Int] {
        var index = [String: Int]()
        for (i, label) in labels.enumerated() { if let label, index[label] == nil { index[label] = i } }
        return TextNorm.spellable(text).compactMap { index[String($0)] }
    }

    /// Greedy CTC words: separator ends a word; repeated frames of one label collapse.
    /// Confidence is the mean max-probability of the word's character frames.
    public func greedyWords() -> [TimedWord] {
        var words = [TimedWord]()
        var text = ""
        var characterFrames = [Int]()
        var confidences = [Float]()
        var previous = -1
        func flush() {
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if !trimmed.isEmpty, let first = characterFrames.first, let last = characterFrames.last {
                let confidence = confidences.reduce(0, +) / Float(confidences.count)
                words.append(TimedWord(text: text.lowercased(), start: origin + Double(first) * hop,
                                       end: origin + Double(last + 1) * hop, confidence: Double(confidence),
                                       timing: .music, source: "master"))
            }
            text = ""
            characterFrames.removeAll(keepingCapacity: true)
            confidences.removeAll(keepingCapacity: true)
        }
        for t in 0..<frames {
            let (id, logp) = argmax(t)
            if id == separator, previous != separator {
                flush()
            } else if id != blank, id != separator {
                if id != previous { text += labels[id] ?? "" }
                characterFrames.append(t)
                confidences.append(exp(logp))
            }
            previous = id
        }
        flush()
        return words
    }

    /// Best CTC path that spells `sequence` inside `range`, with background allowed around and between
    /// characters, minus the background-only path. Per-character support for arbitration.
    public func support(_ range: Range<Int>, sequence: [Int]) -> Double? {
        guard !sequence.isEmpty, range.count >= 2, sequence.count <= range.count else { return nil }
        let states = 2 * sequence.count + 1
        var label = [Int](repeating: -1, count: states)
        for (i, s) in sequence.enumerated() { label[2 * i + 1] = s }
        var skip = [Bool](repeating: false, count: states)
        for s in 2..<states where label[s] >= 0 && label[s] != label[s - 2] { skip[s] = true }
        let negative = -1e9
        func emission(_ t: Int, _ s: Int) -> Double {
            label[s] < 0 ? Double(background(t)) : Double(value(t, label[s]))
        }
        var alpha = [Double](repeating: negative, count: states)
        let first = range.lowerBound
        alpha[0] = emission(first, 0)
        alpha[1] = emission(first, 1)
        var next = alpha
        var nullPath = Double(background(first))
        for t in (first + 1)..<range.upperBound {
            for s in 0..<states {
                var best = alpha[s]
                if s >= 1 { best = max(best, alpha[s - 1]) }
                if s >= 2, skip[s] { best = max(best, alpha[s - 2]) }
                next[s] = best + emission(t, s)
            }
            swap(&alpha, &next)
            nullPath += Double(background(t))
        }
        let forced = max(alpha[states - 1], alpha[states - 2])
        return (forced - nullPath) / Double(sequence.count)
    }
}

public enum TextNorm {
    /// Python's `e4.norm`: lowercase, keep alphanumerics and apostrophes, strip outer apostrophes.
    public static func key(_ text: String) -> String {
        let kept = text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" }
        return String(kept).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
    }

    /// NFKC, lowercase, `[^\w']` removed, outer apostrophes stripped (research `chars_for`).
    public static func spellable(_ text: String) -> String {
        let t = text.precomposedStringWithCompatibilityMapping.lowercased()
        let kept = t.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "'" }
        return String(kept).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
    }

    /// NFKC lowercase word characters only (arbitration's letter comparison).
    public static func letters(_ text: String) -> String {
        String(text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" })
    }
}
