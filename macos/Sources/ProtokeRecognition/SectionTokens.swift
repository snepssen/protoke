import Foundation

/// One sub-word the recogniser heard, in seconds.
public struct HeardToken: Equatable, Sendable {
    public var id: Int
    public var text: String
    public var start: Double
    public var duration: Double
    public var end: Double

    public init(id: Int, text: String, start: Double, duration: Double) {
        self.id = id
        self.text = text
        self.start = start
        self.duration = duration
        end = start + duration
    }

    public func moved(by offset: Double) -> HeardToken { HeardToken(id: id, text: text, start: start + offset, duration: duration) }
}

/// Cuts a song into overlapping sections and joins what was heard in them, as
/// `parakeet_mlx` 0.8.1 does (Apache-2.0, https://github.com/senstella/parakeet-mlx).
public enum SectionTokens {
    /// Sections of `length` samples that share `overlap` samples. A song that fits in one is not cut.
    public static func ranges(count: Int, length: Int, overlap: Int, minimum: Int) -> [Range<Int>] {
        precondition(length > overlap)
        guard count > length else { return count >= minimum ? [0..<count] : [] }
        return stride(from: 0, to: count, by: length - overlap)
            .map { $0..<min($0 + length, count) }
            .prefix { $0.count >= minimum }
    }

    /// Tokens of the song so far, then those of the next section.
    public static func join(_ a: [HeardToken], _ b: [HeardToken], overlap: Double) -> [HeardToken] {
        guard let last = a.last, let first = b.first else { return a.isEmpty ? b : a }
        if last.end <= first.start { return a + b }
        let shared = a.filter { $0.end > first.start - overlap }, other = b.filter { $0.start < last.end + overlap }
        func cut() -> [HeardToken] {
            let middle = (last.end + first.start) / 2
            return a.filter { $0.end <= middle } + b.filter { $0.start >= middle }
        }
        guard shared.count >= 2, other.count >= 2 else { return cut() }
        func same(_ i: Int, _ j: Int) -> Bool { shared[i].id == other[j].id && abs(shared[i].start - other[j].start) < overlap / 2 }

        var pairs = longestRun(shared.count, other.count, same)
        if pairs.count < shared.count / 2 { pairs = longestSubsequence(shared.count, other.count, same) }
        guard let start = pairs.first, let stop = pairs.last else { return cut() }

        let lead = a.count - shared.count
        var joined = Array(a[..<(lead + start.0)])
        for (index, pair) in pairs.enumerated() {
            joined.append(a[lead + pair.0])
            guard index + 1 < pairs.count else { break }
            let next = pairs[index + 1]
            let before = a[(lead + pair.0 + 1)..<(lead + next.0)], after = b[(pair.1 + 1)..<next.1]
            joined += after.count > before.count ? after : before
        }
        return inOrder(joined + b[(stop.1 + 1)...])
    }

    /// The first of the longest unbroken runs of matching pairs.
    private static func longestRun(_ rows: Int, _ columns: Int, _ same: (Int, Int) -> Bool) -> [(Int, Int)] {
        var best = (0, 0, 0)
        for i in 0..<rows {
            for j in 0..<columns {
                var length = 0
                while i + length < rows, j + length < columns, same(i + length, j + length) { length += 1 }
                if length > best.2 { best = (i, j, length) }
            }
        }
        return (0..<best.2).map { (best.0 + $0, best.1 + $0) }
    }

    private static func longestSubsequence(_ rows: Int, _ columns: Int, _ same: (Int, Int) -> Bool) -> [(Int, Int)] {
        var lengths = [[Int]](repeating: [Int](repeating: 0, count: columns + 1), count: rows + 1)
        for i in 1...rows {
            for j in 1...columns {
                lengths[i][j] = same(i - 1, j - 1) ? lengths[i - 1][j - 1] + 1 : max(lengths[i - 1][j], lengths[i][j - 1])
            }
        }
        var pairs = [(Int, Int)](), i = rows, j = columns
        while i > 0, j > 0 {
            if same(i - 1, j - 1) {
                pairs.append((i - 1, j - 1))
                i -= 1
                j -= 1
            } else if lengths[i - 1][j] > lengths[i][j - 1] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }

    /// A token that would start before the previous one starts where that ends.
    private static func inOrder(_ tokens: [HeardToken]) -> [HeardToken] {
        var result = [HeardToken]()
        result.reserveCapacity(tokens.count)
        for token in tokens {
            if let previous = result.last, token.start < previous.start {
                result.append(HeardToken(id: token.id, text: token.text, start: previous.end, duration: max(0, token.end - previous.end)))
            } else {
                result.append(token)
            }
        }
        return result
    }

    /// The text of one vocabulary entry: "▁" is a space, and none comes before a full stop, "!" or "?".
    public static func text(_ piece: String) -> String {
        var text = ""
        for character in piece.replacingOccurrences(of: "\u{2581}", with: " ") {
            if ".!?".contains(character), text.last?.isWhitespace == true { text.removeLast() }
            text.append(character)
        }
        return text
    }

    /// Whole words: a token that starts with a space starts a word (`_join_subwords`).
    public static func words(_ tokens: [HeardToken]) -> [RecognisedWord] {
        var words = [RecognisedWord]()
        for token in tokens {
            let text = Words.strip(token.text)
            guard !text.isEmpty else { continue }
            if token.text.first != " ", !words.isEmpty {
                words[words.count - 1].text += text
                words[words.count - 1].end = token.end
            } else {
                words.append(RecognisedWord(text: text, start: token.start, end: token.end))
            }
        }
        return Words.normalise(words)
    }
}
