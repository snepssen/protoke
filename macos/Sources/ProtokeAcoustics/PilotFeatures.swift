import Foundation

/// Source-rate E9 feature layout. The application stores a reduced trajectory,
/// while parity callers may request the complete matrix for short vectors.
enum PilotFeatures {
    static let width = 94
    static let windows = [5.5, 22.0, 44.0]
    static let bands: [(Double,Double)] = [(60,1_000), (1_000,4_000), (4_000,10_000), (10_000,24_001)]

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard let last = sorted.last else { return 0 }
        let x = Double(sorted.count - 1) * p
        let i = Int(x)
        return i + 1 == sorted.count ? last : sorted[i] + (x - Double(i)) * (sorted[i+1] - sorted[i])
    }

    static func geometry(rate: Int, milliseconds: Double) -> (window: Int, fft: Int) {
        let n = 2 * Int((Double(rate) * milliseconds / 2000).rounded(.toNearestOrEven))
        var k = n
        while true {
            var v = k
            for factor in [2,3,5] { while v.isMultiple(of: factor) { v /= factor } }
            if v == 1 { return (n,k) }
            k += 1
        }
    }

    struct Output {
        let hop: Int
        let samples: Int
        let frames: Int
        let pitchConfidence: [Float]
        let features: [Float]
        let flux: [Float]
    }

    static func measure(_ pcm: [Float], rate: Int, chunk: Int,
                        progress: (Double) -> Void) throws -> Output {
        let hop = Int((Double(rate) * 0.0025).rounded(.toNearestOrEven))
        let count = (pcm.count + hop - 1) / hop
        let pitch = try PilotPitch.analyse(pcm, rate: rate)
        var features = [Float](repeating: 0, count: count * width)
        var flux = [Float](repeating: 0, count: count * 2)
        for (index, ms) in windows.enumerated() {
            try measureWindow(pcm, rate: rate, hop: hop, frames: count, ms: ms,
                              column: 30 * index, chunk: chunk, features: &features, flux: &flux) { x in
                progress((Double(index) + x) / Double(windows.count))
            }
        }
        let frameF0 = (0..<count).map { j -> Int in
            guard !pitch.hz.isEmpty else { return 0 }
            let t = (Double(j * hop) / Double(rate) - 0.025) / 0.01
            return min(pitch.hz.count - 1,max(0,Int(t.rounded(.toNearestOrEven))))
        }
        var confidence = [Float](repeating: 0, count: count)
        if !pitch.hz.isEmpty {
            for j in 0..<count {
                let hz = pitch.hz[frameF0[j]]
                let a = pitch.hz[frameF0[max(0,j-4)]]
                let b = pitch.hz[frameF0[min(count-1,j+4)]]
                let speed = a > 0 && b > 0 ? 12 * (log2(max(55,b)/110) - log2(max(55,a)/110)) : 0
                let base = j * width + 90
                features[base] = hz > 0 ? 1 : 0
                features[base+1] = hz / 500
                features[base+2] = speed
                features[base+3] = abs(speed)
                confidence[j] = pitch.confidence[frameF0[j]]
            }
        }
        return Output(hop: hop, samples: pcm.count, frames: count, pitchConfidence: confidence,
                      features: features, flux: flux)
    }

    private struct Bin {
        let band: Int?
        let low: Int
        let fraction: Float
    }

    private static func banks(rate: Int, fft: Int) -> [Bin] {
        let melMax = log1p(min(10_000.0, Double(rate) / 2) / 700)
        let edges = (0...21).map { 700 * expm1(melMax * Double($0) / 21) }
        // The reference mel bank uses twice the number of positive-frequency
        // bins excluding DC. Odd transforms therefore use the preceding even
        // length for the mel grid, while the broad bands use the actual bins.
        let melFFT = 2 * (fft / 2)
        return (0...fft/2).map { i in
            let f = Double(i * rate) / Double(fft)
            let band = bands.firstIndex(where: { $0.0 <= f && f < $0.1 })
            let melFrequency = Double(i * rate) / Double(melFFT)
            let lo = (0..<21).last(where: { edges[$0] <= melFrequency }) ?? 0
            let fraction = Float(max(0,min(1,(melFrequency - edges[lo]) / (edges[lo+1] - edges[lo]))))
            return Bin(band: band, low: lo, fraction: fraction)
        }
    }

    static func powerVector(_ pcm: [Float], rate: Int, milliseconds: Double, centre: Int) -> [Float] {
        let geom = geometry(rate: rate, milliseconds: milliseconds)
        let n = geom.window
        let w = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let factor = 2 / (Float(geom.fft) * w.reduce(0) { $0 + $1 * $1 })
        let transform = PilotFFT(geom.fft)
        transform.forward((0..<n).map { j in
            let i = centre - n/2 + j
            return (0..<pcm.count).contains(i) ? pcm[i] * w[j] : 0
        })
        return (0...geom.fft/2).map { transform.power($0) * factor }
    }

    private static func measureWindow(_ pcm: [Float], rate: Int, hop: Int, frames: Int, ms: Double,
                                      column: Int, chunk: Int, features: inout [Float],
                                      flux: inout [Float], progress: (Double) -> Void) throws {
        let geom = geometry(rate: rate, milliseconds: ms)
        let n = geom.window
        let w = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let factor = 2 / (Float(geom.fft) * w.reduce(0) { $0 + $1 * $1 })
        let bank = banks(rate: rate, fft: geom.fft)
        let transform = PilotFFT(geom.fft)
        var window = [Float](repeating: 0, count: n)
        let rawWidth = 26
        var raw = [Float](repeating: 0, count: frames * rawWidth)
        var reference = [Double](repeating: 0, count: frames)
        var bins = [Float](repeating: 0, count: 20), band = [Float](repeating: 0, count: 4)
        @inline(__always) func db(_ p: Float) -> Float { 10 * log10(p + 1e-14) }
        try pcm.withUnsafeBufferPointer { pcm in
            try raw.withUnsafeMutableBufferPointer { table in
                for begin in stride(from: 0, to: frames, by: chunk) {
                    try Task.checkCancellation()
                    for i in begin..<min(begin + chunk, frames) {
                        let start = i * hop - n/2
                        if start >= 0 && start + n <= pcm.count {
                            for j in 0..<n { window[j] = pcm[start+j] * w[j] }
                        } else {
                            for j in 0..<n {
                                let at = start + j
                                window[j] = at >= 0 && at < pcm.count ? pcm[at] * w[j] : 0
                            }
                        }
                        transform.forward(window)
                        for j in bins.indices { bins[j] = 0 }
                        for j in band.indices { band[j] = 0 }
                        var total: Float = 0, logTail: Float = 0, linearTail: Float = 0
                        for j in bank.indices {
                            let p = transform.power(j) * factor
                            total += p
                            if j != 0 { logTail += db(p); linearTail += p }
                            let b = bank[j]
                            if let k = b.band { band[k] += p }
                            if (1...20).contains(b.low) { bins[b.low - 1] += p * (1 - b.fraction) }
                            if b.low < 20 { bins[b.low] += p * b.fraction }
                        }
                        let base = i * rawWidth
                        let level = db(total)
                        reference[i] = Double(level)
                        table[base] = level
                        let tail = Float(bank.count - 1)
                        table[base+1] = logTail / tail - db(linearTail / tail)
                        for k in band.indices { table[base+2+k] = db(band[k]) }
                        for k in bins.indices { table[base+6+k] = db(bins[k]) }
                    }
                    progress(0.85 * Double(min(begin + chunk,frames)) / Double(frames))
                }
            }
        }
        let ref = Float(percentile(reference.sorted(),0.95))
        for begin in stride(from: 0, to: frames, by: chunk) {
            try Task.checkCancellation()
            for i in begin..<min(begin + chunk, frames) {
                let a = max(0,i-2)*rawWidth, b = min(frames-1,i+2)*rawWidth
                let r = i * rawWidth, j = i * width + column
                var up: Float = 0, down: Float = 0, fluxUp: Float = 0, sum: Float = 0, squared: Float = 0
                @inline(__always) func mel(_ base: Int, _ k: Int) -> Float { max(ref-75,raw[base+6+k]) }
                for k in 0..<20 {
                    let p = mel(a,k), q = mel(b,k)
                    let lo = max(0,k-1), hi = min(19,k+1)
                    let delta = q - p
                    up += max(0,q-max(mel(a,lo),p,mel(a,hi)))
                    down += max(0,p-max(mel(b,lo),q,mel(b,hi)))
                    fluxUp += max(0,delta)
                    sum += delta
                    squared += delta * delta
                    features[j+10+k] = mel(r,k) - ref
                }
                up /= 20
                down /= 20
                let shape = sqrt(max(0,squared/20 - sum*sum/400))
                let gate = max(0,min(1,(max(raw[a],raw[b])-ref+56)/20))
                features[j] = max(-80,raw[r]-ref)
                features[j+1] = raw[r+1]
                features[j+2] = up
                features[j+3] = down
                features[j+4] = fluxUp / 20
                features[j+5] = shape
                for k in 0..<4 { features[j+6+k] = max(-90,raw[r+2+k]-ref) }
                flux[2*i] += (0.6*up + 0.15*down + 0.5*shape) * gate / 3
                flux[2*i+1] += (0.6*down + 0.15*up + 0.5*shape) * gate / 3
            }
        }
        progress(1)
    }
}
