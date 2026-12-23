import Foundation
import ProtokeNumerics

/// One timed word, as `native_character.word_row` sends it.
struct Word: Decodable {
    struct Span: Decodable {
        let start, end: Double, label: String
        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            (start, end, label) = (try c.decode(Double.self), try c.decode(Double.self), try c.decode(String.self))
        }
    }
    let text: String
    let start, end: Double?
    /// The timing may be shown; deliberately untimed; edited or verified by hand.
    let reliable, untimed, locked: Bool
    /// Measured phones when they may shape the mouth, and whether any exist.
    let phones: [Span], measured: Bool
    let visemes: [Span]

    func timed() throws -> (Double, Double) {
        guard let start, let end else { throw CharacterError("A reliable word has no timing.") }
        return (start, end)
    }
}

struct VisemeSpan { var start, end: Double, viseme: String }

/// `face_visemes.py`: mouth shapes from spelling, measured phones and the voice.
enum Visemes {
    static let shapes: [String: Mouth] = [
        "rest": Mouth(0.86, 0.00, 0.70), "mm": Mouth(0.80, 0.00, 0.40), "ff": Mouth(0.84, 0.14, 0.32),
        "ee": Mouth(1.00, 0.30, 0.58), "eh": Mouth(0.92, 0.52, 0.44), "ah": Mouth(0.86, 1.00, 0.25),
        "oh": Mouth(0.60, 0.86, 0.22), "oo": Mouth(0.40, 0.52, 0.18), "th": Mouth(0.88, 0.26, 0.40),
        "ll": Mouth(0.78, 0.58, 0.36),
    ]
    static let vowels: Set<String> = ["ah", "oh", "oo", "eh", "ee"]
    private static let groups = [
        "oo": "oo", "ou": "oh", "ow": "oh", "oa": "oh", "oi": "oh", "oy": "oh", "ee": "ee", "ea": "ee", "ie": "ee",
        "ei": "ee", "ey": "ee", "ai": "eh", "ay": "eh", "au": "oh", "aw": "oh", "ue": "oo", "ui": "oo", "eu": "oo", "ew": "oo",
    ]
    private static let letters = ["a": "ah", "e": "eh", "i": "ee", "o": "oh", "u": "oo", "y": "ee"]
    private static let consonants = [
        "m": "mm", "b": "mm", "p": "mm", "f": "ff", "v": "ff", "w": "oo", "r": "oo", "th": "th", "s": "th", "z": "th",
        "sh": "oo", "ch": "oo", "j": "oo", "l": "ll",
    ]
    private static let ipa = consonants.merging([
        "ɑ": "ah", "ɐ": "ah", "a": "ah", "æ": "eh", "ɛ": "eh", "ə": "eh", "ɜ": "eh", "ʌ": "ah", "e": "eh", "i": "ee",
        "ɪ": "ee", "j": "ee", "u": "oo", "ʊ": "oo", "y": "oo", "o": "oh", "ɔ": "oh", "ɒ": "oh", "θ": "th", "ð": "th",
        "ʃ": "oo", "ʒ": "oo", "ɹ": "oo", "ɫ": "ll",
    ]) { $1 }
    static let release = 0.14, anticipate = 0.13, glideGap = 0.40, idleAfter = 3.0, minimumHold = 0.055

    static func articulations(_ word: String) -> [(viseme: String, weight: Double)] {
        let text = word.lowercased().unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
            default: false
            }
        }.map(String.init)
        if text.isEmpty { return [("rest", 1)] }
        var sequence: [(viseme: String, weight: Double)] = [], i = 0
        while i < text.count {
            let pair = text[i] + (i + 1 < text.count ? text[i + 1] : "")
            if i + 1 < text.count, let shape = groups[pair] { sequence.append((shape, 2.2)); i += 2; continue }
            // At the end of a word the pair is the last letter alone, as in Python.
            if let shape = consonants[pair] { sequence.append((shape, 1)); i += 2; continue }
            if let shape = letters[text[i]] { sequence.append((shape, 2.2)) }
            else if let shape = consonants[text[i]] { sequence.append((shape, 1)) }
            i += 1
        }
        guard let first = sequence.first else { return [("ll", 1)] }
        var collapsed = [first]
        for item in sequence.dropFirst() {
            if item.viseme == collapsed.last!.viseme { collapsed[collapsed.count - 1].weight += item.weight * 0.4 }
            else { collapsed.append(item) }
        }
        return collapsed
    }

    static func timeline(_ words: [Word]) throws -> [VisemeSpan] {
        var spans: [VisemeSpan] = []
        for word in words where word.reliable {
            let (start, wordEnd) = try word.timed()
            let end = pyMax(wordEnd, start + minimumHold)
            let measured: [VisemeSpan] = word.phones.compactMap { phone in
                let symbol = phone.label.decomposedStringWithCanonicalMapping.unicodeScalars.first { $0 != "ˈ" && $0 != "ˌ" }
                guard let shape = symbol.flatMap({ ipa[String($0)] }), start <= phone.start, phone.start < phone.end, phone.end <= wordEnd else { return nil }
                return VisemeSpan(start: phone.start, end: phone.end, viseme: shape)
            }
            if !measured.isEmpty { spans += measured; continue }
            var sequence = articulations(word.text)
            let available = end - start
            let affordable = max(1, Int(available / minimumHold))
            if sequence.count > affordable {
                let strongest = Array(sequence.indices).stablySorted { sequence[$0].weight > sequence[$1].weight }.prefix(affordable)
                sequence = strongest.sorted().map { sequence[$0] }
            }
            let sum = pySum(sequence.map(\.weight)), total = sum == 0 ? 1 : sum
            var cursor = start
            for item in sequence {
                let step = available * (item.weight / total)
                spans.append(VisemeSpan(start: cursor, end: cursor + step, viseme: item.viseme))
                cursor += step
            }
        }
        return spans.stablySorted { $0.start < $1.start }
    }

    /// A mouth at a time. `isRest` marks the resting mouth itself, not a copy.
    struct Key { var time: Double, mouth: Mouth, isRest: Bool }

    static func keyframes(_ words: [Word], vocals: Vocals?, rest: Mouth) throws -> [Key] {
        let spans = try timeline(words)
        if spans.isEmpty && vocals == nil { return [] }
        var keys: [Key] = [], gaps: [(Double, Double, Double)] = []
        func resting(_ time: Double) { keys.append(Key(time: time, mouth: rest, isRest: true)) }
        func shape(_ time: Double, _ mouth: Mouth) { keys.append(Key(time: time, mouth: mouth, isRest: false)) }
        if let first = spans.first {
            resting(pyMax(0, first.start - anticipate))
            gaps.append((0, first.start, 0.35))
        }
        let uncertain = words.filter { !$0.reliable }
        for (index, span) in spans.enumerated() {
            let (start, end) = (span.start, span.end), base = shapes[span.viseme]!
            if end - start >= 0.30, vowels.contains(span.viseme), let evidence = vocals?.evidence {
                let count = max(1, Int(even((end - start - 0.18) * 12)))
                for i in 0...count {
                    let t = start + 0.09 + Double(i) * (end - start - 0.18) / Double(count)
                    shape(t, vocals!.inflect(t, base, evidence))
                }
            } else if end - start >= 0.30 {
                shape(start + 0.09, base); shape(end - 0.09, base)
            } else if span.viseme == "rest" {
                resting((start + end) / 2)
            } else {
                shape((start + end) / 2, base)
            }
            guard index + 1 < spans.count else {
                resting(end + release)
                gaps.append((end, 1e9, 0.35))
                continue
            }
            let following = spans[index + 1].start, gap = following - end
            if gap <= glideGap {
                if gap >= 0.08, try uncertain.contains(where: { word in
                    let (left, right) = try word.timed()
                    return left < following && right > end
                }) { gaps.append((end, following, 0.08)) }
                continue
            }
            gaps.append((end, following, 0.35))
            resting(end + release)
            resting(following - anticipate)
        }
        if let vocals, !vocals.levels.isEmpty {
            if spans.isEmpty { gaps.append((0, 1e9, 0.35)) }
            var filled: [(Double, Double)] = []
            for (start, end, minimum) in gaps { keys += voiced(vocals, start, end, minimum, rest, &filled) }
            if !filled.isEmpty {
                var runs: [(Double, Double)] = []
                for (start, end) in (filled + spans.map { ($0.start, $0.end) }).stablySorted(<) {
                    if let last = runs.last, start - last.1 <= glideGap { runs[runs.count - 1].1 = pyMax(last.1, end) }
                    else { runs.append((start, end)) }
                }
                let starts = runs.map(\.0)
                keys = keys.filter { key in
                    guard key.isRest else { return true }
                    let i = bisectRight(starts, key.time) - 1
                    return !(i >= 0 && key.time < runs[i].1)
                }
            }
        }
        if rest.skew != 0 {
            for i in keys.indices where !keys[i].isRest { keys[i].mouth.skew = rest.skew * 0.22 }
        }
        return keys.stablySorted { $0.time < $1.time }
    }

    private static func voiced(_ vocals: Vocals, _ start: Double, _ end: Double, _ minimum: Double, _ rest: Mouth,
                               _ performed: inout [(Double, Double)]) -> [Key] {
        var keys: [Key] = []
        for segment in vocals.segments(start, end, minimum: minimum) {
            let from = pyMax(start, segment.0), to = pyMin(end, segment.1)
            performed.append((from, to))
            keys.append(Key(time: pyMax(start, from - anticipate), mouth: rest, isRest: true))
            var time = from, previous = vocals.level(time)
            while time < to {
                if let evidence = vocals.evidence {
                    keys.append(Key(time: time, mouth: vocals.mouth(time, evidence), isRest: false))
                } else {
                    let level = vocals.level(time), rising = level - previous
                    previous = level
                    let width = 0.86 - 0.34 * pyMax(0, pyMin(1, rising * 6))
                    keys.append(Key(time: time, mouth: Mouth(width, 0.16 + 0.84 * level, 0.28), isRest: false))
                }
                time += 1.0 / 14.0
            }
            keys.append(Key(time: pyMin(end, to + release), mouth: rest, isRest: true))
        }
        return keys
    }

    static func sungSpans(_ words: [Word], vocals: Vocals?) throws -> [(Double, Double)] {
        var performing = try timeline(words).map { ($0.start, $0.end) }
        if let vocals, !vocals.levels.isEmpty { performing += vocals.segments(0, 1e9, minimum: 0.35) }
        var merged: [(Double, Double)] = []
        for (start, end) in performing.stablySorted(<) {
            if let last = merged.last, start - last.1 < idleAfter { merged[merged.count - 1].1 = pyMax(last.1, end) }
            else { merged.append((start, end)) }
        }
        return merged
    }

    /// `mouth_at`, with the search index the caller keeps between frames.
    static func mouth(_ keys: [Key], _ time: Double, _ hint: inout Int) -> Mouth {
        var index = hint
        while index + 1 < keys.count && keys[index + 1].time <= time { index += 1 }
        while index > 0 && keys[index].time > time { index -= 1 }
        if time <= keys[0].time { hint = 0; return keys[0].mouth }
        if time >= keys[keys.count - 1].time { hint = keys.count - 1; return keys[keys.count - 1].mouth }
        hint = index
        let start = keys[index], end = keys[min(index + 1, keys.count - 1)], span = end.time - start.time
        if span <= 0 { return end.mouth }
        let t = pyMax(0, pyMin(1, (time - start.time) / span))
        return start.mouth.blended(end.mouth, t * t * (3 - 2 * t))
    }
}

extension Mouth {
    func blended(_ other: Mouth, _ amount: Double) -> Mouth {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
        return Mouth(mix(width, other.width), mix(aperture, other.aperture), mix(curve, other.curve),
                     mix(skew, other.skew), mix(jag, other.jag), mix(weight, other.weight))
    }
    var values: [Double] { [width, aperture, curve, skew, jag, weight] }
}
