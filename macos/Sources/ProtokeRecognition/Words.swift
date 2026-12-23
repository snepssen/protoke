import Foundation

public struct RecognisedWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
}

/// Folds sub-word tokens into words, as `transcribe/base.py` does.
enum Words {
    /// A token starts when it is emitted and ends when the next one is.
    static func merge(tokens: [String], times: [Double], end: Double) -> [RecognisedWord] {
        var words = [RecognisedWord]()
        for (index, token) in tokens.enumerated() {
            let text = strip(token)
            guard !text.isEmpty else { continue }
            let stop = index + 1 < times.count ? times[index + 1] : end
            if token.unicodeScalars.first == " " || words.isEmpty {
                words.append(RecognisedWord(text: text, start: times[index], end: stop))
            } else {
                words[words.count - 1].text += text
                words[words.count - 1].end = stop
            }
        }
        return normalise(words)
    }

    static func normalise(_ words: [RecognisedWord], minimum: Double = 0.04) -> [RecognisedWord] {
        let cleaned = words.compactMap { word -> RecognisedWord? in
            let text = strip(word.text)
            guard !text.isEmpty else { return nil }
            var start = max(0, word.start), end = word.end
            if end < start { swap(&start, &end) }
            return RecognisedWord(text: text, start: start, end: max(end, start + minimum))
        }
        // Python's sort is stable.
        return cleaned.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    static func strip(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
