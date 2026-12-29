#if canImport(Accelerate)
import Accelerate
import Foundation

/// Where the sounds of a known word are: every position weighed together, forwards and backwards (`align43.place`).
struct WordSoundsAlignment {
    static let margin = 0.2
    let model: WordSoundsModel
    let evidence: WordSoundsEvidence

    struct Place {
        /// Moments in seconds, and for each sound (and the word's end) the chance that it starts there.
        let times: [Double], belief: [[Double]]
        /// The chosen starts and the word's end, and the chance that each is within 30 ms.
        let at: [Double], near: [Double]
        /// How well each sound was heard over its own span.
        let heard: [Double]
        let crowding: Double
    }

    private func index(_ kind: String) -> Int { model.states.firstIndex(of: kind)! }

    /// Usual length of each sound, stretched so that the word fits.
    func usual(_ said: [String], _ seconds: Double) -> [Double] {
        let rows = said.map { model.lengths[$0]! }
        var low = -6.0, high = 6.0
        func lengths(_ r: Double) -> [Double] { rows.map { exp($0.log + $0.stretch * r) } }
        for _ in 0..<40 {
            let r = (low + high) / 2
            if lengths(r).reduce(0, +) < seconds { low = r } else { high = r }
        }
        return lengths((low + high) / 2)
    }

    private static func total(_ v: UnsafeBufferPointer<Double>, _ scratch: inout [Double]) -> Double {
        guard !v.isEmpty else { return log(1e-300) }
        var top = -Double.infinity, count = Int32(v.count), sum = 0.0
        vDSP_maxvD(v.baseAddress!, 1, &top, vDSP_Length(v.count))
        guard top > -.infinity else { return log(1e-300) }
        var minus = -top
        vDSP_vsaddD(v.baseAddress!, 1, &minus, &scratch, 1, vDSP_Length(v.count))
        vvexp(&scratch, scratch, &count)
        vDSP_sveD(scratch, 1, &sum, vDSP_Length(v.count))
        return log(sum + 1e-300) + top
    }

    /// `a` and `b` are the word's own edges in seconds; `before` and `after` the kinds of sound next to it, if close.
    func place(_ said: [String], _ a: Double, _ b: Double, before: String?, after: String?) -> Place? {
        let hop = WordSoundsEvidence.hop, p = model.settings, states = evidence.states, z = evidence.sounds, edge = evidence.edges
        let lo = max(0, Int((a - Self.margin) / hop)), hi = min(evidence.frames, Int((b + Self.margin) / hop) + 1), size = hi - lo, n = said.count
        guard n > 0, size >= n + 2 else { return nil }
        let points = size + 1, times = (0..<points).map { Double($0 + lo) * hop }, quiet = states - 1
        func running(_ value: (Int) -> Double) -> [Double] {
            var out = [0.0], sum = 0.0
            for i in lo..<hi { sum += value(i); out.append(sum * p.sound) }
            return out
        }
        let heard = said.map { kind in let k = index(kind); return running { z[$0 * states + k] } }
        // The neighbour's sound or silence, whichever fits.
        func flank(_ kind: String?) -> [Double] { let k = kind.map(index); return running { i in k.map { max(z[i * states + quiet], z[i * states + $0]) } ?? z[i * states + quiet] } }
        let g = (0..<points).map { edge[lo + min($0, size - 1)] * p.edge }
        let left = flank(before), right = flank(after)
        let start = (0..<points).map { left[$0] - abs(times[$0] - a) / p.loose + g[$0] }, end = (0..<points).map { right[size] - right[$0] - abs(times[$0] - b) / p.loose }
        // What each length costs a sound, by its number of frames.
        let prior = zip(said, usual(said, max(b - a, 0.02 * Double(n)))).map { kind, w -> [Double] in
            let sd = model.lengths[kind]!.sd
            return (0..<points).map { lag in lag == 0 ? -.infinity : -0.5 * p.length * pow((log(Double(lag) * hop) - log(w)) / sd, 2) }
        }
        let backwards = prior.map { Array($0.reversed()) }
        var scratch = [Double](repeating: 0, count: points), row = scratch
        func merge(_ v: [[Double]]) -> [Double] {
            (0..<points).map { t in v.map { $0[t] }.withUnsafeBufferPointer { Self.total($0, &scratch) } }
        }
        var forward = [start], ended = [[Double]]()
        for j in 1...n {
            let h = heard[j - 1], from = zip(forward[j - 1], h).map { $0 - $1 }
            var out = [Double](repeating: 0, count: points)
            for t in 0..<points {
                guard t > 0 else { out[t] = log(1e-300); continue }
                // from[f] + prior[t − f], for every f before t
                vDSP_vaddD(from, 1, Array(backwards[j - 1][(points - 1 - t)..<(points - 1)]), 1, &row, 1, vDSP_Length(t))
                out[t] = row.withUnsafeBufferPointer { Self.total(UnsafeBufferPointer(rebasing: $0[0..<t]), &scratch) } + h[t]
            }
            ended.append(out)
            var v = (max(0, j - 3)..<j).map { i in ended[i].map { $0 - p.skip * Double(j - 1 - i) } }
            if j < min(n, 3) { v.append(zip(start, g).map { $0 - $1 - p.skip * Double(j) }) }
            forward.append(zip(merge(v), g).map { $0 + $1 })
        }
        var backward = [[Double]](repeating: end, count: n + 1)
        for j in stride(from: n - 1, through: 0, by: -1) {
            let v = zip(merge(((j + 1)...min(n, j + 3)).map { i in backward[i].map { $0 - p.skip * Double(i - 1 - j) } }), g).map { $0 + $1 }
            let h = heard[j], to = zip(v, h).map { $0 + $1 }
            for f in 0..<points {
                let count = points - 1 - f
                guard count > 0 else { backward[j][f] = log(1e-300); continue }
                to.withUnsafeBufferPointer { to in prior[j].withUnsafeBufferPointer { prior in vDSP_vaddD(to.baseAddress! + f + 1, 1, prior.baseAddress! + 1, 1, &row, 1, vDSP_Length(count)) } }
                backward[j][f] = row.withUnsafeBufferPointer { Self.total(UnsafeBufferPointer(rebasing: $0[0..<count]), &scratch) } - h[f]
            }
        }
        let all = zip(forward[n], backward[n]).map { $0 + $1 }.withUnsafeBufferPointer { Self.total($0, &scratch) }
        let belief = zip(forward, backward).map { zip($0, $1).map { exp(min(0, max(-60, $0 + $1 - all))) } }
        func smooth(_ q: [Double], _ w: [Double]) -> [Double] {
            let half = w.count / 2
            return q.indices.map { i in w.indices.reduce(0) { sum, k in let j = i + k - half; return q.indices.contains(j) ? sum + q[j] * w[k] : sum } }
        }
        var at = [Double](), near = [Double](), last = 0
        for q in belief {
            let blur = smooth(q, [1, 2, 3, 2, 1])
            var best = last
            for i in last..<points where blur[i] > blur[best] { best = i }
            last = best
            at.append(times[last])
            near.append(min(1, max(0, (max(0, last - 6)...min(points - 1, last + 6)).reduce(0) { $0 + q[$1] })))
            last = min(last + 1, points - 1)
        }
        return Place(times: times, belief: belief, at: at, near: near, heard: fit(said, at), crowding: min((at[n - 1] - at[0]) / Double(max(1, n - 1)), 0.2) / 0.1)
    }

    /// Mean log probability of each expected sound over its own span (`score44.fit_of`).
    func fit(_ said: [String], _ at: [Double]) -> [Double] {
        let frames = evidence.frames, states = evidence.states
        let i = at.map { min(frames, max(0, Int(($0 / WordSoundsEvidence.hop).rounded(.toNearestOrEven)))) }
        return said.indices.map { n in
            let a = i[n], b = i[n + 1], k = index(said[n]), from = min(a, frames - 1), to = a < frames ? max(b, a + 1) : b
            return (from..<max(from, to)).reduce(0) { $0 + evidence.sounds[$1 * states + k] } / Double(max(1, b - a))
        }
    }
}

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
