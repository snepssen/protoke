#if canImport(Accelerate)
import Foundation

/// Letters for each sound, also in irregular words (`letters44.py`): the strict map first, the rest by lowest cost.
enum WordSoundsSpelling {
    private static let same = 1.0, cross = 2.5, silent = 0.8, unwritten = 1.2, margin = 0.35
    private static let vowelLetters = Set("aeiouyæøåäöü".map(String.init)), vowelSounds = Set("aeiouyæøœɑɐəɚɛɜɝɪɔʊʌʉɵᵻɒ".unicodeScalars)

    static func normal(_ sound: String) -> String { sound.replacingOccurrences(of: "ː", with: "").replacingOccurrences(of: "g", with: "ɡ") }

    /// The number of letters before each sound after the first, where the spelling says.
    static func letters(_ word: String, _ sounds: [String], rules: [String: String]) -> [Int: Int] {
        guard !word.contains(where: \.isNumber) else { return [:] }         // "1999" is read out, not spelled
        let strict = PilotGraphemeMapping(word: word, groups: sounds.map { PilotPhoneGroup(family: .vowel, phones: [$0]) }, language: "en-US", rules: rules, reduced: false).transitions
        return strict.count == sounds.count - 1 ? strict : soft(word, sounds, rules).merging(strict) { $1 }
    }

    static func soft(_ word: String, _ sounds: [String], _ rules: [String: String]) -> [Int: Int] {
        let w = word.lowercased().replacingOccurrences(of: "’", with: "'").map(String.init), s = sounds.map(normal), n = w.count, m = s.count
        guard n > 0, m > 1, n <= 80, m <= 80 else { return [:] }
        let written = rules.mapValues { Set($0.split(separator: " ").map { $0.replacingOccurrences(of: "+", with: "") }) }
        func ways(_ i: Int, _ p: Int) -> [(letters: Int, sounds: Int, cost: Double)] {
            guard i < n else { return p < m ? [(0, 1, unwritten)] : [] }
            var out = [(1, 0, silent)]
            if p < m { out.append((0, 1, unwritten)) }
            for k in 1...min(4, n - i) {
                let doubled = k == 2 && w[i] == w[i + 1] && !["a", "e", "o"].contains(w[i])
                guard let values = written[doubled ? w[i] : w[i..<(i + k)].joined()], p < m else { continue }
                for q in 1...min(3, m - p) where values.contains(s[p..<(p + q)].joined()) { out.append((k, q, k == 1 ? 0 : 0.05)) }
            }
            if p < m { out.append((1, 1, vowelLetters.contains(w[i]) == s[p].unicodeScalars.contains(where: vowelSounds.contains) ? same : cross)) }
            return out
        }
        var first = [[Double]](repeating: .init(repeating: .infinity, count: m + 1), count: n + 1), rest = first, next = first
        first[0][0] = 0
        rest[n][m] = 0
        for i in 0...n { for p in 0...m { for v in ways(i, p) { first[i + v.letters][p + v.sounds] = min(first[i + v.letters][p + v.sounds], first[i][p] + v.cost) } } }
        for i in stride(from: n, through: 0, by: -1) {
            for p in stride(from: m, through: 0, by: -1) {
                for v in ways(i, p) {
                    let cost = rest[i + v.letters][p + v.sounds] + v.cost
                    rest[i][p] = min(rest[i][p], cost)
                    if v.letters > 0, v.sounds > 0 { next[i][p] = min(next[i][p], cost) }
                }
            }
        }
        var out: [Int: Int] = [:]
        for p in 1..<m {
            let cost = (0...n).map { first[$0][p] + next[$0][p] }, order = cost.indices.sorted { (cost[$0], $0) < (cost[$1], $1) }, best = order[0]
            if cost[best].isFinite, best > 0, best < n, cost[order[1]] - cost[best] >= margin { out[p] = best }
        }
        return out
    }
}
#endif
