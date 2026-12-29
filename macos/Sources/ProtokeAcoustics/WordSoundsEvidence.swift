#if canImport(Accelerate)
import Foundation
import ProtokePhonetics

/// What is heard every 5 ms, before any word is considered (`align43.read`).
struct WordSoundsEvidence {
    static let hop = 0.005
    let frames: Int, states: Int
    /// Log probability of each kind of sound, a row per frame.
    let sounds: [Double]
    /// Log-odds that the sound changes.
    let edges: [Double]
    let level: [Float], voiced: [Float], pitch: [Float]

    /// - ctc: log probability of blank and of each kind, a row of eleven per frame.
    /// - x, shared: measurements and network outputs on the same frames.
    init(x: [Float], ctc: [Double], shared: [Float], model: WordSoundsModel) {
        let width = PilotFeatures.width, extra = model.network.outputs, n = x.count / width, states = model.states.count
        (frames, self.states) = (n, states)
        let change = Self.change(x, n)
        var sounds = [Double](repeating: 0, count: n * states), edges = [Double](repeating: 0, count: n)
        var wide = [Double](repeating: 0, count: width + 11 + extra), narrow = [Double](repeating: 0, count: 30 + 11 + extra)
        func read(_ v: [Double], _ r: WordSoundsModel.Reader, _ k: Int) -> Double {
            var sum = r.bias[k]
            r.weights[k].withUnsafeBufferPointer { w in for i in v.indices { sum += min(5, max(-5, (v[i] - r.mean[i]) / r.scale[i])) * w[i] } }
            return sum
        }
        for i in 0..<n {
            for k in 0..<width { wide[k] = Double(x[i * width + k]) }
            for k in 0..<30 { narrow[k] = change[i * 30 + k] }
            for k in 0..<11 { wide[width + k] = ctc[i * 11 + k]; narrow[30 + k] = ctc[i * 11 + k] }
            for k in 0..<extra {
                let p = min(0.99, max(0.01, Double(shared[i * extra + k]))), odds = log(p / (1 - p))
                wide[width + 11 + k] = odds
                narrow[41 + k] = odds
            }
            let row = (0..<states).map { read(wide, model.sound, $0) }, top = row.max()!, sum = log(row.reduce(0) { $0 + exp($1 - top) })
            for k in 0..<states { sounds[i * states + k] = min(0, max(-7, row[k] - top - sum)) }
            edges[i] = min(7, max(-7, read(narrow, model.edge, 0)))
        }
        (self.sounds, self.edges) = (sounds, edges)
        level = (0..<n).map { x[$0 * width] }
        voiced = (0..<n).map { x[$0 * width + 90] }
        pitch = (0..<n).map { x[$0 * width + 91] }
    }

    /// Evidence that is already read, without level, voicing or pitch.
    init(sounds: [Double], edges: [Double], states: Int) {
        (self.sounds, self.edges, self.states, frames) = (sounds, edges, states, edges.count)
        level = .init(repeating: 0, count: edges.count)
        (voiced, pitch) = (level, level)
    }

    /// How much the sound differs 10, 20 and 40 ms after a moment from the same time before it.
    static func change(_ x: [Float], _ n: Int) -> [Double] {
        let width = PilotFeatures.width, columns = 26, pad = 9
        var total = [Double](repeating: 0, count: (n + 2 * pad + 1) * columns), out = [Double](repeating: 0, count: n * 30)
        guard n > 0 else { return out }
        for i in 0..<(n + 2 * pad) {
            let r = min(n - 1, max(0, i - pad)) * width
            func value(_ k: Int) -> Float { k < 20 ? x[r + 40 + k] - x[r + 30] : k == 20 ? x[r] : k < 25 ? x[r + 6 + k - 21] : x[r + 90] * 10 }
            for k in 0..<columns { total[(i + 1) * columns + k] = total[i * columns + k] + Double(value(k)) }
        }
        var d = [Double](repeating: 0, count: columns)
        for i in 0..<n {
            for (block, span) in [2, 4, 8].enumerated() {
                let c = i + pad, o = i * 30 + block * 10
                for k in 0..<columns { d[k] = (total[(c + span) * columns + k] - 2 * total[c * columns + k] + total[(c - span) * columns + k]) / Double(span) }
                let mean = d[0..<20].reduce(0, +) / 20
                out[o] = sqrt(d[0..<20].reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 20)
                out[o + 1] = d[20]
                out[o + 2] = abs(d[20])
                for k in 0..<5 { out[o + 3 + k] = abs(d[21 + k]) }
                out[o + 8] = d[23]
                out[o + 9] = d[25]
            }
        }
        return out
    }

    /// The recogniser's sounds gathered into kinds, at every 5 ms.
    static func gather(_ evidence: AcousticEvidence, frames: Int, model: WordSoundsModel) -> [Double] {
        let place = evidence.labels.enumerated().map { index, label -> Int? in
            index == evidence.blankIndex ? 0 : model.kind(label).flatMap { model.states.firstIndex(of: $0) }.map { $0 + 1 }
        }
        let rate = Double(evidence.sampleRate), first = Double(evidence.firstFrameSample), step = Double(evidence.frameHop), labels = evidence.labels.count
        var rows = [Double](repeating: 0, count: evidence.frameCount * 11), out = [Double](repeating: 0, count: frames * 11)
        for i in 0..<evidence.frameCount { for k in 0..<labels { if let p = place[k] { rows[i * 11 + p] += exp(Double(evidence.logProbabilities[i * labels + k])) } } }
        for i in 0..<frames {
            let j = min(evidence.frameCount - 1, max(0, Int(((Double(i) * hop * rate - first) / step + 1e-6).rounded(.down))))
            for k in 0..<11 { out[i * 11 + k] = log(rows[j * 11 + k] + 1e-8) }
        }
        return out
    }

    /// Everything from the sound itself.
    static func measure(_ pcm: [Float], rate: Int, phonemes: AcousticEvidence, model: WordSoundsModel) throws -> Self {
        let loudest = max(1e-6, pcm.reduce(Float(0)) { max($0, abs($1)) }), audio = pcm.map { $0 / loudest * 0.7 }
        let data = try PilotFeatures.measure(audio, rate: rate, chunk: 1024) { _ in }
        let network = try model.network.run(data.features, frames: data.frames), extra = model.network.outputs, width = PilotFeatures.width
        let n = Int(Double(pcm.count) / Double(rate) / hop), step = Double(data.hop) / Double(rate)
        var x = [Float](), shared = [Float]()
        x.reserveCapacity(n * width)
        shared.reserveCapacity(n * extra)
        for i in 0..<n {
            let j = min(data.frames - 1, Int((Double(i) * hop / step).rounded(.toNearestOrEven)))
            x.append(contentsOf: data.features[(j * width)..<((j + 1) * width)])
            shared.append(contentsOf: network[(j * extra)..<((j + 1) * extra)])
        }
        return Self(x: x, ctc: gather(phonemes, frames: n, model: model), shared: shared, model: model)
    }
}
#endif
