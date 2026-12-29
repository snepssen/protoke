import Foundation
import ProtokeNumerics
#if canImport(Accelerate)
import Accelerate
#endif

/// The curves behind each effect of the accepted looks (`research/e57c/REPORT.md`).
enum ScoreInstruments {
    typealias N = ScoreNumbers
    typealias Tracks = [String: [Double]]
    typealias Events = [SIMD4<Float>]

    // MARK: Ribbons

    /// The instruments that do the most, the busiest first. A song without stems has one strip for all of it.
    static func cast(_ s: ScoreSignals, limit: Int = 6) -> [ScoreSignals.Lane] {
        let useful = s.lanes.map { ($0, mean($0.activity.map { $0 * $0 })) }.stablySorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
        return useful.isEmpty ? [mix(s)] : useful
    }
    static func mix(_ s: ScoreSignals) -> ScoreSignals.Lane { .init(id: "mix", role: "mix", share: 0.42, activity: s.energy.map { $0 * 0.42 }) }

    static func ribbons(_ s: ScoreSignals, _ lanes: [ScoreSignals.Lane], reduced: Bool, turned: Double = 0) -> [(tracks: Tracks, events: Events)] {
        let time = s.time, travel = reduced ? 0.32 : 1.0, launches = ripples(s, lanes)
        let rate = N.blur(N.slope(s.beat).map { $0 * N.rate }, 18).map { min(3.8, max(0.65, $0)) }
        let phrase = N.blur(s.phrase(), 65), spread = N.spring(s.fullness.map { N.smoothstep(0.22, 0.74, $0) }, 1.25)
        return lanes.enumerated().map { i, lane in
            let place = 2 * Double.pi * Double(i) / Double(lanes.count) + turned
            // A slow wave runs on the song's beat. Each instrument carries its own strip a little faster.
            let energy = N.spring(lane.activity.map { N.smoothstep(0.035, 0.77, $0) }, 4.3), opening = N.spring(energy, 1.55)
            let phase = N.runningSum(zip(rate, energy).map { $0 * (0.135 + 0.072 * $1) * travel }).map { 2 * Double.pi / N.rate * $0 }
            let orbit = time.map { 0.195 * $0 * travel + place }, bend = zip(s.bend(lane.id), energy).map(*)
            func made(_ body: (Int) -> Double) -> [Double] { time.indices.map(body) }
            let tracks: Tracks = [
                "orbitX": made { 0.22 * cos(orbit[$0]) + travel * 0.135 * opening[$0] * sin(0.31 * phase[$0] + place) },
                "orbitY": made { 0.248 + 0.056 * sin(orbit[$0]) + travel * 0.065 * opening[$0] * cos(place - 0.26 * phase[$0]) },
                "lean": made { 0.078 * sin(orbit[$0] + 0.41) + travel * (0.059 * opening[$0] * sin(0.23 * phase[$0]) + 0.12 * phrase[$0]) },
                "span": made { 1.72 + 0.055 * spread[$0] + 0.25 * opening[$0] * travel + 0.07 * cos(orbit[$0]) },
                "arch": made { 0.155 + 0.072 * cos(orbit[$0] + 0.35) + travel * (0.20 * opening[$0] + 0.071 * spread[$0]) },
                "pitch": bend.map { $0 * travel }, "phase": phase.map { $0 + place }, "energy": energy.map { $0 * (reduced ? 0.64 : 1) }, "activity": opening.map { $0 * travel },
                "twist": made { 0.52 * sin(orbit[$0]) + 0.28 * opening[$0] * sin(0.21 * phase[$0]) }, "depth": made { 0.32 * sin(orbit[$0] + 0.83) + 0.077 * opening[$0] },
            ]
            return (tracks, reduced ? [] : launches[i].filter { Double($0.x) < time[time.count - 1] })
        }
    }

    /// Light starts along a strip where its own instrument sets in. A change of the arrangement starts it on the two strongest.
    static func ripples(_ s: ScoreSignals, _ lanes: [ScoreSignals.Lane]) -> [Events] {
        var rows = lanes.enumerated().map { lane, item -> [(time: Double, strength: Double, tone: Double, speed: Double)] in
            let fast = N.blur(item.activity, 2.1), rise = fast.indices.map { fast[$0] - fast[max(0, $0 - 8)] }
            var own: [(time: Double, strength: Double, tone: Double, speed: Double)] = []
            for index in N.peaks(rise, height: 0.079, prominence: 0.046, distance: 53) where fast[index] > 0.13 {
                own.append((s.time[index], min(1.55, 0.29 + 3.1 * rise[index]), lane % 3 > 0 ? 1 : -0.80, (0.82 + 0.064 * Double(lane)) * (own.count % 2 > 0 ? -1 : 1)))
            }
            return own
        }
        for accent in s.accents where accent.kind == .change {
            let index = min(pyRoundInt(accent.time * N.rate), s.time.count - 1)
            guard index >= 0 else { continue }
            let strongest = Array(lanes.indices).stablySorted { lanes[$0].activity[index] > lanes[$1].activity[index] }.prefix(2)
            for (offset, lane) in strongest.enumerated() {
                let at = accent.time + 0.18 * Double(offset)
                rows[lane].removeAll { abs($0.time - at) <= 0.53 }
                rows[lane].append((at, 0.62 + accent.strength * 0.73, accent.isRight ? -1 : 1, 0.91 * (offset > 0 ? -1 : 1)))
            }
        }
        return rows.map { $0.sorted { $0.time < $1.time }.map { SIMD4(Float($0.time), Float($0.strength), Float($0.tone), Float($0.speed)) } }
    }

    // MARK: Bands

    /// Ten logarithmic frequency bands of a sound at every sixtieth of a second.
    enum Bands {
        static let rate = 24_000, size = 4096, count = 10
        static let edges = (0...count).map { 35 * pow(10_000 / 35, Double($0) / Double(count)) }

        /// Power in each band, on the sound's own clock.
        static func power(_ pcm: [Float], count frames: Int) -> [[Double]] {
            let taper = hanning(size), transform = FourierTransform(size: size)
            #if canImport(Accelerate)
            let fast = vDSP_create_fftsetupD(12, FFTRadix(kFFTRadix2))!
            defer { vDSP_destroy_fftsetupD(fast) }
            #endif
            let bins = (0..<count).map { band in (0...size / 2).filter { let hertz = Double($0) * Double(rate) / Double(size); return hertz >= edges[band] && hertz < edges[band + 1] } }
            let block = 128, parts = (frames + block - 1) / block, blocks = Slots<[[Double]]>(parts)
            DispatchQueue.concurrentPerform(iterations: parts) { index in
                let from = index * block, to = min(frames, from + block)
                var out = [[Double]](repeating: [Double](repeating: 0, count: to - from), count: count)
                var real = [Double](repeating: 0, count: size), imaginary = real, first = [Double](repeating: 0, count: size / 2 + 1), second = first
                for frame in stride(from: from, to: to, by: 2) {
                    let isPair = frame + 1 < to
                    let a = pyRoundInt(Double(frame) / N.rate * Double(rate)) - size / 2, b = pyRoundInt(Double(frame + 1) / N.rate * Double(rate)) - size / 2
                    for i in 0..<size {
                        real[i] = a + i >= 0 && a + i < pcm.count ? Double(pcm[a + i]) * taper[i] : 0
                        imaginary[i] = isPair && b + i >= 0 && b + i < pcm.count ? Double(pcm[b + i]) * taper[i] : 0
                    }
                    real.withUnsafeMutableBufferPointer { re in imaginary.withUnsafeMutableBufferPointer { im in
                        #if canImport(Accelerate)
                        var split = DSPDoubleSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                        vDSP_fft_zipD(fast, &split, 1, 12, FFTDirection(FFT_FORWARD))
                        #else
                        transform.forward(re.baseAddress!, im.baseAddress!)
                        #endif
                        transform.powers(re.baseAddress!, im.baseAddress!) { first[$0] = $1; second[$0] = $2 }
                    } }
                    for (band, wanted) in bins.enumerated() {
                        out[band][frame - from] = wanted.reduce(0) { $0 + first[$1] }
                        if isPair { out[band][frame + 1 - from] = wanted.reduce(0) { $0 + second[$1] } }
                    }
                }
                blocks[index] = out
            }
            return (0..<count).map { band in blocks.values.flatMap { $0![band] } }
        }

        /// How far each bar stands, from 0 to 1: against its own strong moments, and lower for a band the song hardly has.
        static func heights(_ power: [[Double]]) -> [[Double]] {
            let level = power.map { $0.map { $0.squareRoot() } }, top = level.map { $0.max() ?? 0 }.max() ?? 0
            let usual = level.map { max(percentile($0, 95), top * 0.003 + 1e-8) }, most = usual.max() ?? 1
            return zip(level, usual).map { row, usual in
                let prominent = min(1, max(0.48, pow(usual / most, 0.25)))
                return row.map { N.smoothstep(-26, 6, 20 * log10(max($0, 1e-8) / usual)) * (0.45 + 0.55 * prominent) }
            }
        }

        /// A bar rises quickly and falls slowly. Its peak hangs for a moment, then falls evenly.
        static func settled(_ values: [Double], attack: Double = 0.042, release: Double = 0.21, hold: Double = 0.23) -> (bar: [Double], peak: [Double]) {
            var bar = 0.0, tip = 0.0, life = 0.0
            let up = 1 - exp(-1 / (N.rate * attack)), down = 1 - exp(-1 / (N.rate * release))
            var bars: [Double] = [], tips: [Double] = []
            bars.reserveCapacity(values.count); tips.reserveCapacity(values.count)
            for value in values {
                bar += (value - bar) * (value > bar ? up : down)
                life = max(0, bar >= tip ? hold : life - 1 / N.rate)
                tip = max(bar, tip - (life == 0 ? 0.66 / N.rate : 0))
                bars.append(bar); tips.append(tip)
            }
            return (bars, tips)
        }
    }

    /// The sounds a bank listens to. What a song does not have is heard through the master.
    static func sources(_ choice: String, _ evidence: ScoreEvidence) -> (name: String, sources: [ScoreEvidence.Source]) {
        let own = choice == "master" ? [] : evidence.stems.filter { !["vocals", "backing-vocals"].contains($0.role) && (choice == "instruments" || $0.id == choice) }
        return own.isEmpty ? ("master", [evidence.master]) : (choice, own)
    }

    static func heights(_ s: ScoreSignals, _ sources: [ScoreEvidence.Source], ffmpeg: String?) throws -> [[Double]] {
        var total = [[Double]](repeating: [Double](repeating: 0, count: s.time.count), count: Bands.count)
        // Most of the time goes into reading the files, so a few are read at once.
        let heard = Slots<Result<[[Double]], any Error>>(sources.count), lanes = min(4, sources.count), count = s.time.count
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            for i in stride(from: lane, to: sources.count, by: lanes) { heard[i] = Result { Bands.power(try SongAudio.floats(sources[i].path, rate: Bands.rate, ffmpeg: ffmpeg), count: count) } }
        }
        for (i, source) in sources.enumerated() {
            let own = try heard[i]!.get(), isMaster = source.id == s.evidence.master.id
            let shift = Double(source.offset) / 1e6, isMoved = !isMaster && (shift != 0 || s.evidence.lag.contains { $0 != 0 })
            let places = isMoved ? zip(s.time, interpolate(s.time, s.evidence.clock, s.evidence.lag)).map { $0 + $1 - shift } : s.time
            for band in own.indices { for (i, v) in (isMoved ? interpolate(places, s.time, own[band], left: 0, right: 0) : own[band]).enumerated() { total[band][i] += v } }
        }
        return Bands.heights(total)
    }

    /// One bank of bars. The right one answers a little slower than the left.
    static func bank(_ s: ScoreSignals, _ heights: [[Double]], isRight: Bool, reduced: Bool) -> Tracks {
        var rows = heights.map { Bands.settled($0) }
        if isRight { rows = rows.map { Bands.settled($0.bar, attack: 0.06, release: 0.29, hold: 0.37) } }
        let phrase = s.phrase(), count = Double(Bands.count), weights = (1...Bands.count).map(Double.init), all = weights.reduce(0, +)
        let density = s.time.indices.map { i in rows.reduce(0) { $0 + $1.bar[i] } / count }
        let tilt = s.time.indices.map { i in zip(rows, weights).reduce(0) { $0 + $1.0.bar[i] * $1.1 } / all - density[i] }
        let rise = N.spring(s.time.indices.map { N.smoothstep(0.16, 0.67, density[$0]) * (0.58 + 0.42 * s.fullness[$0]) * (1 - 0.24 * s.tension[$0]) }, isRight ? 2.8 : 3.2)
        var arc = N.spring(s.time.indices.map { tilt[$0] * 7 + 0.32 * phrase[$0] * (isRight ? -1 : 1) }, 3.1)
        if reduced { arc = arc.map { $0 * 0.18 } }
        var tracks: Tracks = ["width": rise.map { 0.77 + 0.23 * $0 }, "arc": arc, "stagger": zip(rise, arc).map { (0.17 + 0.28 * $0 + 0.22 * $1) * (reduced ? 0.30 : 1) }, "rise": rise, "balance": phrase]
        for (k, row) in rows.enumerated() { tracks["band\(k)"] = row.bar; tracks["peak\(k)"] = row.peak }
        guard reduced else { return tracks }
        // Little is left of the banks' own movement, and half of the bars'.
        func calm(_ values: [Double], _ factor: Double) -> [Double] { let middle = mean(values); return N.blur(values, 19).map { factor * $0 + (1 - factor) * middle } }
        return Dictionary(uniqueKeysWithValues: tracks.map { ($0, calm($1, ["arc", "stagger", "width", "rise", "balance"].contains($0) ? 0.10 : 0.47)) })
    }
}
