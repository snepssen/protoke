import Foundation
import ProtokeDirector
import ProtokeNumerics

/// What a song offers to a performance: its stems by name on the master's clock, made fair between loud and quiet songs.
///
/// Everything comes from the measurements the song already has, and from the drum stem's own hits. Nothing here decides what is shown.
struct ScoreEvidence {
    struct Source {
        let id, role, path: String
        /// Microseconds the stem starts after the master.
        let offset: Int
        let values: [String: [Double]]
    }
    enum Group: String, CaseIterable { case drums, bass, lead, backing, chords, pads, winds, sounds }
    static let roles: [Group: Set<String>] = [.drums: ["drums", "percussion"], .bass: ["bass"], .lead: ["vocals"], .backing: ["backing-vocals"], .chords: ["piano", "guitar", "keyboards"],
                                              .pads: ["synth", "strings"], .winds: ["brass", "woodwinds"], .sounds: ["effects"]]
    struct Hit { let time: Double, isHigh: Bool, strength, confidence: Double }

    let step: Double
    let master: Source, stems: [Source]
    let structure: PyDict
    /// Sung words that are timed, on the master's clock.
    let words: [(start: Double, end: Double)]
    /// Where sound effects set in, in seconds of their own stem.
    let entrances: [Double]
    let clock: [Double]
    /// How late the stems run against the master, by time.
    let lag: [Double]

    init(step: Double, sources: [Source], structure: PyDict, words: [(start: Double, end: Double)], entrances: [Double]) {
        (self.step, self.structure, self.words, self.entrances) = (step, structure, words, entrances)
        master = sources.first { $0.role == "master" }!
        stems = sources.filter { $0.role != "master" }
        let count = master.values["rms"]!.count
        clock = (0..<count).map { Double($0) * step }
        lag = Self.lag(master, stems, clock, step)
    }

    // MARK: Clock

    /// A stem's measurement where the master's clock would have it without any slip.
    private static func placed(_ source: Source, _ name: String, _ clock: [Double], _ step: Double) -> [Double] {
        let values = source.values[name] ?? [], n = clock.count
        let whole = values.count >= n ? Array(values[..<n]) : values + [Double](repeating: 0, count: n - values.count)
        guard source.offset != 0 else { return whole }
        let shift = Double(source.offset) / 1e6
        return interpolate(clock.map { $0 - shift }, (0..<values.count).map { Double($0) * step }, values, left: 0, right: 0)
    }

    /// Stems of a song that was edited after they were made can slip in the middle of it. Without clear agreement they stay where they are.
    private static func lag(_ master: Source, _ stems: [Source], _ clock: [Double], _ step: Double) -> [Double] {
        let n = clock.count, still = [Double](repeating: 0, count: n)
        guard !stems.isEmpty, n > 0, clock[n - 1] >= 16 else { return still }
        var squares = still
        for stem in stems { for (i, v) in placed(stem, "rms", clock, step).enumerated() { squares[i] += v * v } }
        func changes(_ values: [Double]) -> [Double] {
            let logs = values.map { log($0 + 1e-3) }
            return logs.indices.map { logs[$0] - ($0 > 0 ? logs[$0 - 1] : 0) }
        }
        let a = changes(master.values["rms"]!), b = changes(squares.map { $0.squareRoot() })
        let starts = Array(stride(from: 0.0, to: Double(n) * step - 12, by: 6))
        let found = Slots<(Double, Double)?>(starts.count)
        DispatchQueue.concurrentPerform(iterations: starts.count) { index in
            let t = starts[index], i = Int(t / step), j = min(Int((t + 16) / step), n - 26)
            var best = -Double.infinity, at = 0
            for k in -25...25 where i + k >= 0 && j > i {
                let score = ScoreNumbers.correlation(a[i..<j], b[i + k..<j + k])
                if score > best || score == best && k > at { (best, at) = (score, k) }
            }
            found[index] = best > 0.5 ? .some((t + 8, Double(at) * step)) : .some(nil)
        }
        let sure = found.values.compactMap { $0 ?? nil }
        guard !sure.isEmpty else { return still }
        let steady = sure.indices.map { i in median(sure[max(0, i - 2)..<min(sure.count, i + 3)].map(\.1)) }
        var near = 0
        return clock.map { time in
            while near + 1 < sure.count, abs(sure[near + 1].0 - time) < abs(sure[near].0 - time) { near += 1 }
            return steady[near]
        }
    }

    func stem(_ source: Source, _ name: String) -> [Double] {
        let values = Self.placed(source, name, clock, step)
        return lag.contains { $0 != 0 } ? interpolate(zip(clock, lag).map(+), clock, values) : values
    }
    private func onMaster(_ time: Double) -> Double { time - interpolate([time], clock, lag)[0] }

    // MARK: Loudness

    /// How loud each part of the band is, and how far to trust it: 1 for a stem of its own, less for a part heard through the master.
    func powers() -> [Group: (values: [Double], trust: Double)] {
        var out: [Group: (values: [Double], trust: Double)] = [:]
        let nothing = [Double](repeating: 0, count: clock.count)
        func band(_ name: String) -> [Double] { master.values[name] ?? nothing }
        for group in Group.allCases {
            let own = stems.filter { Self.roles[group]!.contains($0.role) }
            if !own.isEmpty {
                var squares = nothing
                for source in own { for (i, v) in stem(source, "rms").enumerated() { squares[i] += v * v } }
                out[group] = (squares.map { $0.squareRoot() }, 1)
                continue
            }
            switch group {
            case .bass: out[group] = (zip(band("sub"), band("bass")).map { ($0 * $0 + $1 * $1).squareRoot() }, 0.7)
            case .drums:
                let flux = band("flux")
                out[group] = (zip(flux, ScoreNumbers.around(flux, 0.4, step)).map { max(0, $0 - $1 * 0.8) }, 0.6)
            case .lead:
                guard !words.isEmpty else { out[group] = (band("mid"), 0.25); continue }
                var sung = nothing
                for word in words {
                    let from = Int(word.start / step), to = min(sung.count, Int(word.end / step) + 1)
                    for i in max(0, from)..<max(0, max(from, to)) { sung[i] = 1 }
                }
                out[group] = (zip(band("mid"), ScoreNumbers.around(sung, 0.06, step)).map { $0 * (0.15 + 0.85 * $1) }, 0.6)
            case .pads: out[group] = (band("highMid"), 0.3)
            default: out[group] = (nothing, 0)
            }
        }
        return out
    }

    // MARK: Hits

    /// Hits of the drum stem, or of the whole mix when there is none. Only the song itself is the measure, so a quiet master has as many.
    func hits(ffmpeg: String?) -> [Hit] {
        if let drums = stems.first(where: { $0.role == "drums" }), let pcm = try? SongAudio.floats(drums.path, rate: DrumHits.rate, ffmpeg: ffmpeg) {
            let shift = Double(drums.offset) / 1e6
            return DrumHits.find(pcm).map { Hit(time: onMaster($0.time + shift), isHigh: $0.isHigh, strength: $0.strength, confidence: $0.confidence) }
        }
        let rms = master.values["rms"]!, floor = 0.02 * percentile(rms, 95)
        var rows: [(time: Double, order: Int, isHigh: Bool, strength: Double)] = []
        // Sorted by name when two happen at once: hat, kick, snare.
        for (order, field) in [(1, "bassFlux"), (2, "flux"), (0, "trebleFlux")] {
            guard let v = master.values[field] else { continue }
            let top = 1.65 * percentile(v, 88)
            var last = -9.0
            for i in v.indices where v[i] >= top && rms[i] > floor && v[i] >= (i > 0 ? v[i - 1] : 0) && v[i] > (i + 1 < v.count ? v[i + 1] : 0) {
                let time = Double(i) * step
                if time - last >= 0.085 { last = time; rows.append((time, order, order == 0, min(1, v[i] / (2.2 * top)))) }
            }
        }
        return rows.sorted { ($0.time, $0.order) < ($1.time, $1.order) }.map { Hit(time: $0.time, isHigh: $0.isHigh, strength: $0.strength, confidence: 0.5) }
    }

    /// Where the sound effects set in, at least a second and a half apart.
    var soundPhrases: [Double] {
        var out: [Double] = []
        for time in entrances.map(onMaster).sorted() where time - (out.last ?? -.infinity) > 1.5 { out.append(time) }
        return out.filter { $0 >= -0.5 }
    }
}

/// Low, body and high hits on a drum stem: what a listener would call kick, snare and hat.
///
/// A small measurement, not a trained model. Each band's rise is compared with that band's own strong hits in the same song.
enum DrumHits {
    static let rate = 24_000
    private static let hop = 120, size = 768, third = 256
    private static let bands: [(low: Double, high: Double)] = [(35, 115), (1200, 3800), (6500, 11500), (150, 420)]
    struct Row { let time: Double, isHigh: Bool, strength, confidence: Double }

    static func find(_ pcm: [Float]) -> [Row] {
        let n = max(1, (pcm.count - size) / hop)
        guard pcm.count > size else { return [] }
        let levels = self.levels(pcm, n), step = Double(hop) / Double(rate), back = max(1, pyRoundInt(0.02 / step))
        let rises = levels.map { v -> [Double] in
            let loud = percentile(v, 99)
            return v.indices.map { max(0, v[$0] - v[max(0, $0 - back)]) * min(1, max(0, (v[$0] - loud + 3.2) / 2.2)) }
        }
        let strong = rises.map { r -> Double? in let some = r.filter { $0 > 0.05 }; return some.isEmpty ? nil : percentile(some, 97) }
        let bright = percentile(levels[2], 90)
        var rows: [(row: Row, name: Int)] = []
        for k in 0..<3 {
            let r = rises[k]
            guard r.count(where: { $0 > 0.05 }) > 50, let top = strong[k] else { continue }
            let gap = [0.11, 0.12, 0.07][k]
            var last = -1e9
            for i in r.indices where r[i] >= 0.36 * top && r[i] >= (i > 0 ? r[i - 1] : 0) && r[i] > (i + 1 < r.count ? r[i + 1] : 0) {
                let share = rises.indices.map { q in rises[q][max(0, i - 3)..<min(n, i + 4)].max()! / max(1e-6, strong[q] ?? 1) }
                if k == 0, share[0] < 0.8 * share[2] * (levels[2][i] > bright ? 1 : 0) { continue }
                if k == 1, share[1] < 0.62 * max(share[2], share[0]) { continue }
                if k == 2, share[1] > 1.15 * share[2] { continue }
                let time = (Double(i * hop) + Double(size) / 2) / Double(rate) - 0.006
                if time - last < gap { continue }
                last = time
                let other = share.indices.filter { $0 != k }.map { share[$0] }.max()!
                rows.append((Row(time: time, isHigh: k == 2, strength: min(1, r[i] / top), confidence: min(0.95, max(0.2, 0.45 + 0.4 * (share[k] - other)))), [1, 2, 0][k]))
            }
        }
        return rows.sorted { ($0.row.time, $0.name) < ($1.row.time, $1.name) }.map(\.row)
    }

    /// The loudness of each band in every frame. A transform of 768 is three of 256 put together.
    private static func levels(_ pcm: [Float], _ n: Int) -> [[Double]] {
        let taper = hanning(size), transform = FourierTransform(size: third)
        let bins = bands.map { band in (0...size / 2).filter { let hertz = Double($0) * Double(rate) / Double(size); return hertz >= band.low && hertz < band.high } }
        let turns = (0..<size).map { i -> (Double, Double) in let angle = -2 * Double.pi * Double(i) / Double(size); return (cos(angle), sin(angle)) }
        let block = 2048, parts = (n + block - 1) / block, blocks = Slots<[[Double]]>(parts)
        DispatchQueue.concurrentPerform(iterations: parts) { index in
            let from = index * block, to = min(n, from + block)
            var out = [[Double]](repeating: [Double](repeating: 0, count: to - from), count: 4)
            var real = [[Double]](repeating: [Double](repeating: 0, count: third), count: 3), imaginary = real
            for frame in stride(from: from, to: to, by: 2) {
                // Two real frames go through one complex transform.
                let isPair = frame + 1 < to
                for r in 0..<3 {
                    for i in 0..<third {
                        let at = 3 * i + r
                        real[r][i] = Double(pcm[frame * hop + at] * Float(taper[at]))
                        imaginary[r][i] = isPair ? Double(pcm[(frame + 1) * hop + at] * Float(taper[at])) : 0
                    }
                    real[r].withUnsafeMutableBufferPointer { re in imaginary[r].withUnsafeMutableBufferPointer { im in transform.forward(re.baseAddress!, im.baseAddress!) } }
                }
                func value(_ k: Int) -> (Double, Double) {
                    var x = 0.0, y = 0.0
                    for r in 0..<3 {
                        let (c, s) = turns[(r * k) % size], a = real[r][k % third], b = imaginary[r][k % third]
                        x += a * c - b * s
                        y += a * s + b * c
                    }
                    return (x, y)
                }
                for (band, wanted) in bins.enumerated() {
                    var first = 0.0, second = 0.0
                    for k in wanted {
                        let (ar, ai) = value(k), (br, bi) = value((size - k) % size)
                        let xr = (ar + br) / 2, xi = (ai - bi) / 2, yr = (ai + bi) / 2, yi = (br - ar) / 2
                        first += xr * xr + xi * xi
                        second += yr * yr + yi * yi
                    }
                    out[band][frame - from] = log10(first + 1e-7)
                    if isPair { out[band][frame + 1 - from] = log10(second + 1e-7) }
                }
            }
            blocks[index] = out
        }
        return (0..<4).map { band in blocks.values.flatMap { $0![band] } }
    }
}
