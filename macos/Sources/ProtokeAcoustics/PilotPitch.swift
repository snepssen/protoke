import Foundation

enum PilotPitch {
    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var a = a, b = b
        while b != 0 { (a,b) = (b,a % b) }
        return a
    }

    private static func i0(_ x: Double) -> Double {
        var term = 1.0, sum = 1.0
        for n in 1...25 {
            term *= x * x / (4 * Double(n * n))
            sum += term
            if term <= sum * 1e-16 { break }
        }
        return sum
    }

    /// Same centred Kaiser(5) polyphase low pass as the Stem Forge offline YIN input.
    static func resample(_ source: [Float], rate: Int) -> [Float] {
        let factor = gcd(rate, 16_000)
        let up = 16_000 / factor, down = rate / factor
        if up == 1 && down == 1 { return source }
        let maxRate = max(up, down), half = 10 * maxRate
        let kaiser = i0(5.0)
        let filter = (-half...half).map { i in
            let x = Double(i) / Double(maxRate)
            let alpha = Double(i) / Double(half)
            let sinc = i == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            return sinc * i0(5 * sqrt(max(0, 1 - alpha * alpha))) / kaiser
        }
        let norm = Double(up) / filter.reduce(0, +)
        let taps = (0..<up).map { phase in
            stride(from: (phase + half) % up, through: filter.count - 1, by: up).map { i in
                ((phase + half - i) / up, filter[i] * norm)
            }
        }
        var result = [Float](repeating: 0, count: (source.count * up + down - 1) / down)
        source.withUnsafeBufferPointer { pcm in
            result.withUnsafeMutableBufferPointer { out in
                for i in out.indices {
                    let p = i * down
                    let base = p / up
                    var y = 0.0
                    for (shift, weight) in taps[p % up] {
                        let j = base + shift
                        if j >= 0 && j < pcm.count { y += Double(pcm[j]) * weight }
                    }
                    out[i] = Float(y)
                }
            }
        }
        return result
    }

    struct Track {
        let hz: [Float]
        let confidence: [Float]
    }

    static func analyse(_ pcm: [Float], rate: Int) throws -> Track {
        let signal = resample(pcm, rate: rate)
        let width = 800, hop = 160, minLag = 14, maxLag = 291
        let span = width + maxLag + 1
        let count = max(0, (signal.count - span) / hop)
        guard count > 0 else { return Track(hz: [], confidence: []) }
        let intensity = (0..<(signal.count / hop)).map { j in
            sqrt(signal[j * hop..<(j + 1) * hop].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(hop))
        }
        let gate = PilotFeatures.percentile(intensity.sorted(), 0.95) * pow(10, -35.0 / 20)
        let transform = PilotFFT(2048), reference = PilotFFT(2048)
        var pitch = [Float](repeating: 0, count: count), confidence = pitch
        var energy = [Double](repeating: 0, count: span + 1)
        var dn = [Double](repeating: 1, count: maxLag + 1)
        for i in 0..<count {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            let start = i * hop
            let block = Array(signal[start..<(start + span)])
            for j in block.indices { energy[j + 1] = energy[j] + Double(block[j]) * Double(block[j]) }
            let power = energy[width]
            guard power > 1e-20 && sqrt(power / Double(width)) >= gate else { continue }
            reference.forward(Array(block.prefix(width)))
            transform.forward(block)
            transform.correlate(with: reference)
            var cumulative = 0.0
            for lag in 1...maxLag {
                let difference = max(0, power + energy[lag + width] - energy[lag] - 2 * transform.correlation(lag))
                cumulative += difference
                dn[lag] = difference * Double(lag) / max(cumulative, 1e-20)
            }
            guard var lag = (minLag...maxLag).first(where: { dn[$0] < 0.15 }) else { continue }
            while lag < maxLag && dn[lag + 1] < dn[lag] { lag += 1 }
            var position = Double(lag)
            if lag < maxLag {
                let a = dn[lag-1], b = dn[lag], c = dn[lag+1]
                let d = a - 2 * b + c
                if d > 0 { position += 0.5 * (a-c) / d }
            }
            pitch[i] = Float(16_000 / position)
            confidence[i] = Float(max(0, min(1, 1 - dn[lag])))
        }
        return Track(hz: pitch, confidence: confidence)
    }
}
