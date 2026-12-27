#if canImport(Accelerate)
import Foundation
import ProtokePhonetics

/// Was a sound of the dictionary really made? (`research/e49/facts49.py`)
///
/// The recogniser is asked twice about the whole word, with the sound and without it, and a small network weighs
/// that against the alignment. The same facts say how sure a cut is.
struct WordSoundsPhones {
    typealias Sound = (ipa: String, kind: String)
    /// Log probabilities of the recogniser's own sounds, a row per 20 ms.
    let logs: [Float], labels: Int, frames: Int, blank: Int
    private let first: [Unicode.Scalar?], kinds: [String?]

    init(_ evidence: AcousticEvidence, model: WordSoundsModel) {
        (logs, labels, frames, blank) = (evidence.logProbabilities.map { Float($0) }, evidence.labels.count, evidence.frameCount, evidence.blankIndex)
        first = evidence.labels.map(\.unicodeScalars.first)
        kinds = evidence.labels.enumerated().map { $0.offset == evidence.blankIndex ? nil : model.kind($0.element) }
    }

    static func time(_ frame: Int) -> Double { (Double(frame) + 0.5) * 0.02 + 0.0025 }

    /// Per frame and sound: log probability of exactly this sound (any label that starts with the same letter), of its kind, and of nothing.
    func spell(_ range: Range<Int>, _ sounds: [Sound]) -> (phone: [[Double]], kind: [[Double]], blank: [Double]) {
        let exact = sounds.map { s in (0..<labels).filter { kinds[$0] == s.kind && first[$0] == s.ipa.unicodeScalars.first } }, alike = sounds.map { s in (0..<labels).filter { kinds[$0] == s.kind } }
        func read(_ sets: [[Int]]) -> [[Double]] {
            range.map { t in sets.map { set in log(set.reduce(0) { $0 + exp(Double(logs[t * labels + $1])) } + 1e-7) } }
        }
        return (read(exact), read(alike), range.map { log(exp(Double(logs[$0 * labels + blank])) + 1e-7) })
    }

    private static let never = -1e9

    private static func add(_ a: Double, _ b: Double) -> Double {
        let top = max(a, b)
        return top + log1p(exp(min(a, b) - top))
    }

    /// log P(all sounds) − log P(all but one), for each of them, from one pass forwards and one backwards. `same[k]`: k and k + 1 are alike.
    static func without(_ e: [[Double]], _ blank: [Double], _ same: [Bool]) -> (gain: [Double], fit: Double) {
        let frames = e.count, n = e[0].count, states = 2 * n + 1
        func emit(_ t: Int, _ s: Int) -> Double { s % 2 == 0 ? blank[t] : e[t][s / 2] }
        // From sound to sound without a pause, where they differ.
        let leap = (0..<states).map { $0 % 2 == 1 && $0 >= 3 && !same[$0 / 2 - 1] }
        var f = [[Double]](repeating: .init(repeating: never, count: states), count: frames), b = f
        f[0][0] = emit(0, 0)
        f[0][1] = emit(0, 1)
        b[frames - 1][states - 1] = 0
        b[frames - 1][states - 2] = 0
        for t in 1..<frames {
            for s in 0..<states {
                var v = f[t - 1][s]
                if s > 0 { v = add(v, f[t - 1][s - 1]) }
                if leap[s] { v = add(v, f[t - 1][s - 2]) }
                f[t][s] = v + emit(t, s)
            }
        }
        for t in stride(from: frames - 2, through: 0, by: -1) {
            for s in 0..<states {
                var v = b[t + 1][s] + emit(t + 1, s)
                if s + 1 < states { v = add(v, b[t + 1][s + 1] + emit(t + 1, s + 1)) }
                if s + 2 < states, leap[s + 2] { v = add(v, b[t + 1][s + 2] + emit(t + 1, s + 2)) }
                b[t][s] = v
            }
        }
        let whole = add(f[frames - 1][states - 1], f[frames - 1][states - 2])
        let gain = (0..<n).map { k -> Double in
            let s = 2 * k + 1
            func come(_ t: Int) -> Double { add(f[t][s - 1], s > 1 ? f[t][s - 2] : never) }
            guard k + 1 < n else { return whole - come(frames - 1) }
            var ways = (1..<frames).map { come($0 - 1) + emit($0, s + 2) + b[$0][s + 2] }
            if k == 0 { ways.append(emit(0, s + 2) + b[0][s + 2]) }
            let top = ways.max()!
            return whole - (top + log(ways.reduce(0) { $0 + exp($1 - top) } + 1e-300))
        }
        return (gain, whole / Double(frames))
    }
}

extension WordSoundsModel {
    /// Two small networks over the facts of a sound, and how often each kind is left out in the speech they learned from.
    struct Performed: Decodable {
        struct Layer: Decodable { let weights: [[Double]], bias: [Double] }
        struct Net: Decodable {
            let mean: [Double], scale: [Double], layers: [Layer], use: [Int]

            func ask(_ facts: [Double]) -> Double {
                var v = facts.indices.map { min(5, max(-5, (facts[$0] - mean[$0]) / scale[$0])) }
                for (i, layer) in layers.enumerated() {
                    v = zip(layer.weights, layer.bias).map { w, b in zip(w, v).reduce(b) { $0 + $1.0 * $1.1 } }
                    if i + 1 < layers.count { v = v.map { $0 / (1 + exp(-$0)) } }
                }
                return v[0]
            }

            func fits(_ width: Int, _ facts: Int) -> Bool {
                var size = width
                for layer in layers {
                    guard !layer.weights.isEmpty, layer.bias.count == layer.weights.count, layer.weights.allSatisfy({ $0.count == size }) else { return false }
                    size = layer.weights.count
                }
                return size == 1 && mean.count == width && scale.count == width && scale.allSatisfy { $0 > 0 } && use.allSatisfy { (0..<facts).contains($0) }
            }
        }

        let missing: Net, sure: Net
        /// How often (log-odds) each kind is left out at each place in the speech this was learned from, and any sound on average.
        /// That habit belongs to the language and is taken out again.
        let habit: [String: Double], usual: Double
        /// From this answer on a sound is called missing (log-odds), and from this chance on a cut may be shown.
        let missingLimit: Double, limit: Double

        /// For each sound: is it called missing; and the chance that the cut before it is right.
        func judge(_ facts: [[Double]], _ kinds: [String]) -> (missing: [Bool], sure: [Double]) {
            let n = facts.count
            return (facts.indices.map { k in
                let place = k == 0 ? "first" : k == n - 1 ? "last" : "middle"
                return missing.ask(missing.use.map { facts[k][$0] }) - (habit["\(kinds[k]) \(place)"] ?? usual) + usual >= missingLimit
            }, facts.indices.map { k in
                1 / (1 + exp(-sure.ask(sure.use.map { facts[k][$0] } + sure.use.map { k > 0 ? facts[k - 1][$0] : 0 })))
            })
        }
    }
}

struct WordSoundsFacts {
    typealias Sound = WordSoundsPhones.Sound
    typealias Neighbour = (sounds: [Sound], start: Double, end: Double)
    /// Facts that need no spectrum: 22 numbers, then the kinds of the sound and of its two neighbours.
    static let width = 22 + 10 + 11 + 11

    let alignment: WordSoundsAlignment, phones: WordSoundsPhones

    func rows(_ said: [Sound], _ a: Double, _ b: Double, _ place: WordSoundsAlignment.Place, left: Neighbour?, right: Neighbour?) -> [[Double]] {
        let n = said.count, hop = WordSoundsEvidence.hop, model = alignment.model, z = alignment.evidence.sounds, edge = alignment.evidence.edges, states = alignment.evidence.states, count = alignment.evidence.frames
        let at = place.at, kinds = said.map(\.kind), usual = alignment.usual(kinds, max(at[n] - at[0], 0.02 * Double(n)))
        let index = at.map { min(count - 1, max(0, Int(($0 / hop).rounded(.toNearestOrEven)))) }
        let around = (left.map { Array($0.sounds.suffix(3)) } ?? [], right.map { Array($0.sounds.prefix(3)) } ?? []), all = around.0 + said + around.1, offset = around.0.count
        var lo = max(0, Int((left.map { max(a - 0.25, $0.start) } ?? a - 0.1) / 0.02)), hi = min(phones.frames, Int((right.map { min(b + 0.25, $0.end) } ?? b + 0.1) / 0.02) + 1)
        if hi - lo < all.count + 1 { lo = max(0, hi - all.count - 2); hi = min(phones.frames, lo + all.count + 2) }
        let heard = phones.spell(lo..<max(lo, hi), all)
        var one = [Double](repeating: 0, count: all.count), two = one, fit = -5.0
        if hi - lo > all.count {
            func alike(_ key: (Sound) -> String) -> [Bool] { zip(all, all.dropFirst()).map { key($0) == key($1) } + [false] }
            (one, fit) = WordSoundsPhones.without(heard.phone, heard.blank, alike { String($0.ipa.unicodeScalars.first.map(Character.init) ?? " ") })
            two = WordSoundsPhones.without(heard.kind, heard.blank, alike(\.kind)).gain
        }
        func odds(_ v: Double) -> Double { let c = min(0.999, max(0.001, v)); return log(c / (1 - c)) }
        func bend(_ i: Int) -> Double { edge[max(0, i - 3)..<min(edge.count, i + 4)].max() ?? 0 }
        func hot(_ kind: String?, none: Bool) -> [Double] { model.states.dropLast().map { $0 == kind ? 1 : 0 } + (none ? [kind == nil ? 1 : 0] : []) }
        return (0..<n).map { k -> [Double] in
            let u = index[k], v = max(u + 1, index[k + 1]), kind = model.states.firstIndex(of: kinds[k])!
            let zone = (0..<max(0, hi - lo)).filter { let t = WordSoundsPhones.time(lo + $0); return t >= at[k] - 0.05 && t <= at[k + 1] + 0.05 }
            let core = zone.filter { let t = WordSoundsPhones.time(lo + $0); return t >= at[k] - 0.01 && t <= at[k + 1] + 0.01 }
            func best(_ m: [[Double]], _ s: [Int]) -> Double { s.map { m[$0][offset + k] }.max() ?? -16 }
            let loudest: Double = (u..<min(count, v)).map { z[$0 * states + kind] }.max() ?? -7, length: Double = log(max(at[k + 1] - at[k], hop) / usual[k])
            let skipped: Double = 1 - min(1, place.belief[k].reduce(0, +)), crowd: Double = min((at[n - 1] - at[0]) / Double(max(1, n - 1)), 0.2) / 0.1
            let before: Double = k > 0 ? place.heard[k - 1] : 0, after: Double = k + 1 < n ? place.heard[k + 1] : 0, quiet: Double = zone.map { heard.blank[$0] }.min() ?? 0
            var row: [Double] = [odds(place.near[k]), odds(place.near[k + 1]), skipped, length, place.heard[k], loudest, before, after]
            row += [bend(u), v < edge.count ? bend(v) : 0, crowd, Double(min(n, 12)) / 6, k == 0 ? 1 : 0, k == n - 1 ? 1 : 0] as [Double]
            row += [min(12, max(-12, one[offset + k])), min(12, max(-12, two[offset + k])), best(heard.phone, zone), best(heard.kind, zone)] as [Double]
            row += [quiet, best(heard.phone, core), best(heard.kind, core), fit] as [Double]
            row += hot(kinds[k], none: false)
            row += hot(k > 0 ? kinds[k - 1] : left?.sounds.last?.kind, none: true)
            row += hot(k + 1 < n ? kinds[k + 1] : right?.sounds.first?.kind, none: true)
            return row
        }
    }
}
#endif
