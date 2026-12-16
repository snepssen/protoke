/// Python `difflib.SequenceMatcher(None, a, b, autojunk=False).ratio()`, so arbitration decisions made
/// natively match the research measurements exactly. Ratcliff–Obershelp: the longest matching block,
/// ties broken by the earliest position in `a`, then in `b`, recursively on both sides.
public enum SequenceMatcher {
    public static func ratio(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        let total = x.count + y.count
        guard total > 0 else { return 1 }
        return 2 * Double(matches(x, y)) / Double(total)
    }

    static func matches(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Int {
        var positions = [Unicode.Scalar: [Int]]()
        for (j, c) in b.enumerated() { positions[c, default: []].append(j) }
        var total = 0
        var queue = [(0, a.count, 0, b.count)]
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            let (i, j, k) = longest(a, positions, alo, ahi, blo, bhi)
            guard k > 0 else { continue }
            total += k
            if alo < i, blo < j { queue.append((alo, i, blo, j)) }
            if i + k < ahi, j + k < bhi { queue.append((i + k, ahi, j + k, bhi)) }
        }
        return total
    }

    /// difflib's `find_longest_match` without junk: dynamic programming over `b2j`.
    static func longest(_ a: [Unicode.Scalar], _ positions: [Unicode.Scalar: [Int]],
                        _ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (Int, Int, Int) {
        var besti = alo, bestj = blo, bestsize = 0
        var lengths = [Int: Int]()
        for i in alo..<ahi {
            var next = [Int: Int]()
            for j in positions[a[i]] ?? [] {
                if j < blo { continue }
                if j >= bhi { break }
                let k = (lengths[j - 1] ?? 0) + 1
                next[j] = k
                if k > bestsize {
                    besti = i - k + 1
                    bestj = j - k + 1
                    bestsize = k
                }
            }
            lengths = next
        }
        return (besti, bestj, bestsize)
    }
}
