import Foundation

struct PilotGraphemeMapping {
    private struct Chunk: Hashable {
        let letters: Range<Int>
        let phones: Range<Int>
    }
    private struct Path: Hashable {
        let cost: Int
        let chunks: [Chunk]
    }
    private struct Position: Hashable { let letter: Int, phone: Int }

    let transitions: [Int:Int]
    let unambiguous: [Bool]

    init(word: String, groups: [PilotPhoneGroup], language: String, rules: [String:String], reduced: Bool) {
        let letters = word.map { String($0).precomposedStringWithCanonicalMapping
            .folding(options:.caseInsensitive,locale:nil).replacingOccurrences(of:"’",with:"'") }
        let phones = groups.flatMap(\.phones).map { $0.replacingOccurrences(of:"ː",with:"").replacingOccurrences(of:"g",with:"ɡ") }
        let paths: [Path]
        if language != "en-US" || phones.isEmpty || letters.count > 80 || phones.count > 80 {
            paths = []
        } else if reduced, let weak = Self.weak(letters.joined(),phones:phones) {
            var i = 0, p = 0, chunks = [Chunk]()
            for (grapheme,expected) in weak {
                let j = i+grapheme.count, q = p+expected.count
                guard j <= letters.count, q <= phones.count, letters[i..<j].joined() == grapheme,
                      Array(phones[p..<q]) == expected else { break }
                chunks.append(Chunk(letters:i..<j,phones:p..<q))
                i = j
                p = q
            }
            paths = i == letters.count && p == phones.count ? [Path(cost:0,chunks:chunks)] : []
        } else {
            paths = Self.paths(letters,phones,rules)
        }
        guard !paths.isEmpty, paths.count <= 64 else {
            transitions = [:]
            unambiguous = [Bool](repeating:false,count:groups.count)
            return
        }
        var cuts = [Int:Int](), mapped = [Bool](), p = 0
        for (i,g) in groups.enumerated() {
            if i > 0 {
                let choices: [Int?] = paths.map { path in
                    if path.chunks.contains(where:{ $0.phones.lowerBound < p && p < $0.phones.upperBound }) { return nil }
                    return path.chunks.filter { $0.phones.upperBound <= p }.map(\.letters.upperBound).max() ?? 0
                }
                if let c = choices.first ?? nil, c > 0, c < letters.count, choices.allSatisfy({ $0 == c }) { cuts[i] = c }
            }
            let q = p+g.phones.count
            let coverage = Set(paths.map { $0.chunks.filter { max($0.phones.lowerBound,p) < min($0.phones.upperBound,q) }.map(\.letters) })
            mapped.append(coverage.count == 1)
            p = q
        }
        transitions = cuts
        unambiguous = mapped
    }

    private static func weak(_ word: String, phones: [String]) -> [(String,[String])]? {
        switch word {
        case "and": [("a",phones == ["n"] ? [] : ["ə"]),("n",["n"]),("d",phones == ["ə","n","d"] ? ["d"] : [])]
        case "the": [("th",["ð"]),("e",["ə"])]
        case "of": [("o",["ə"]),("f",phones == ["ə"] ? [] : ["v"])]
        case "to": [("t",["t"]),("o",["ə"])]
        default: nil
        }
    }

    private static func paths(_ letters: [String], _ phones: [String], _ rules: [String:String]) -> [Path] {
        var cache = [Position:[Path]]()
        func find(_ i: Int,_ p: Int) -> [Path] {
            if i == letters.count { return p == phones.count ? [Path(cost:0,chunks:[])] : [] }
            let key = Position(letter:i,phone:p)
            if let value = cache[key] { return value }
            var paths = Set<Path>()
            for j in i+1...min(letters.count,i+4) {
                let grapheme = letters[i..<j].joined()
                var value = rules[grapheme]
                if grapheme.count == 2, let first = grapheme.first, first == grapheme.last,
                   "bcdflmnprstz".contains(first) { value = rules[String(first)] }
                var alternatives = (value ?? "").split(separator:" ").map {
                    ($0.split(separator:"+").map(String.init),grapheme.count == 1 ? 0 : 50)
                }
                if grapheme == "'" || (j == i+1 && grapheme.unicodeScalars.allSatisfy({
                    !CharacterSet.alphanumerics.contains($0)
                })) { alternatives.append(([],0)) }
                let tail = letters[j...].joined()
                if (grapheme == "e" && ["","s","d","ly"].contains(tail)) ||
                   (grapheme == "gh" && i > 0) ||
                   (["k","w"].contains(grapheme) && i == 0 && j < letters.count && ["n","r"].contains(letters[j])) ||
                   (grapheme == "b" && i > 0 && letters[i-1] == "m" && tail.isEmpty) {
                    alternatives.append(([],150))
                }
                for (s,cost) in alternatives {
                    let q = p+s.count
                    guard q <= phones.count, Array(phones[p..<q]) == s else { continue }
                    for path in find(j,q) {
                        paths.insert(Path(cost:cost+path.cost,chunks:[Chunk(letters:i..<j,phones:p..<q)]+path.chunks))
                    }
                }
            }
            let best = paths.map(\.cost).min() ?? 0
            let selected = Array(paths.filter { $0.cost <= best+75 }.sorted {
                if $0.cost != $1.cost { return $0.cost < $1.cost }
                return $0.chunks.lexicographicallyPrecedes($1.chunks) {
                    ($0.letters.lowerBound,$0.letters.upperBound,$0.phones.lowerBound,$0.phones.upperBound) <
                        ($1.letters.lowerBound,$1.letters.upperBound,$1.phones.lowerBound,$1.phones.upperBound)
                }
            }.prefix(65))
            cache[key] = selected
            return selected
        }
        return find(0,0)
    }
}
