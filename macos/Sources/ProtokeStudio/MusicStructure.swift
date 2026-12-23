import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// `music_structure.build`: beats, sections and slow curves of a song, from its
/// measurements and, when there is one, the acoustic performance. Every
/// estimate says how sure it is and how it was made.
struct MusicStructure {
    static let version = 2, grid = 0.05
    private static let meter = 4

    /// Step of the measurements in seconds.
    let step: Double, duration: Double
    private let master: [String: [Double]]

    /// The structure kept from earlier, or made now and kept.
    /// - timeline: a performance timeline's file.
    static func analyse(_ evidence: MusicEvidence, timeline path: String?, cache: String?, ffmpeg: String?) throws -> PyValue {
        let sum = path.flatMap { try? FileIdentity.sha256(of: URL(fileURLWithPath: $0)) }
        let stems = evidence.sources.map { [.str($0.track.id), .str($0.track.role), .int($0.track.offset), .str($0.signature)] as [PyValue] }
        let key = MusicEvidence.key(["native", .int(version), .list(stems.map(PyValue.list)), .int(evidence.step), sum.map(PyValue.str) ?? .none])
        let file = cache.map { "\($0)/structure/\(key).json" }
        if let file, let data = FileManager.default.contents(atPath: file), let known = try? PyValue.parse(data), known["schema"] == "protoke.music-structure/1" { return known }
        var timeline = sum == nil ? nil : path.map { PyValue.dict(readTable($0)) }
        // Anything else is not a performance timeline, and the song is analysed without it.
        if timeline?["events"]?.listValue == nil || timeline?["channels"]?.dictValue == nil { timeline = nil }
        let pcm = try? SongAudio.floats(evidence.master.track.path, rate: StemMeasure.rate, ffmpeg: ffmpeg)
        let made = build(evidence, timeline: timeline, pcm: pcm)
        if let file {
            try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? writeAtomically(made.dumped(), toPath: file)
        }
        return made
    }

    static func build(_ evidence: MusicEvidence, timeline: PyValue?, pcm: [Float]?) -> PyValue {
        MusicStructure(evidence).document(evidence, timeline, pcm)
    }

    private init(_ evidence: MusicEvidence) {
        step = Double(evidence.step) / 1e6
        duration = Double(evidence.duration) / 1e6
        master = evidence.master.measure.values.mapValues { $0.map(Double.init) }
    }

    private static func normalised(_ x: [Double], _ low: Double = 5, _ high: Double = 95) -> [Double] {
        guard !x.isEmpty else { return x }
        let sorted = x.sorted(), a = percentile(sorted: sorted, low), width = max(percentile(sorted: sorted, high) - a, 1e-9)
        return x.map { min(max(($0 - a) / width, 0), 1) }
    }
    private static func logged(_ x: [Double], _ scale: Double) -> [Double] { x.map { log1p($0 * scale) } }

    // MARK: Beats

    /// How much is starting at each frame, above what is usual around it.
    private func onsets() -> [Double] {
        let raw = zip(Self.logged(master["flux"]!, 1000), Self.logged(master["bassFlux"]!, 1000)).map { $0 + 0.5 * $1 }
        let radius = max(1, Int(even(0.5 / step))), width = 2 * radius + 1, weight = 1 / Double(width)
        var padded = [Double](repeating: 0, count: raw.count + 2 * radius)
        padded.replaceSubrange(radius..<radius + raw.count, with: raw)
        let kernel = [Double](repeating: weight, count: width)
        return padded.withUnsafeBufferPointer { padded in
            raw.indices.map { max(0, raw[$0] - dot(padded.baseAddress! + $0, kernel, width)) }
        }
    }

    /// The tempo in eight-second windows, with a broad preference for 120.
    private func tempo(_ onsets: [Double]) -> (centres: [Double], bpm: [Double], confidence: [Double]) {
        let lags = Array(Int(60.0 / 200 / step)...Int(60.0 / 60 / step)), rates = lags.map { 60 / (Double($0) * step) }
        let prior = rates.map { exp(-0.5 * power(log2($0 / 120) / 0.9, 2)) }
        let window = Int(8 / step), hop = Int(2 / step)
        var centres: [Double] = [], bpm: [Double] = [], confidence: [Double] = []
        for start in stride(from: 0, to: max(1, onsets.count - window + 1), by: hop) {
            let piece = onsets[start..<min(onsets.count, start + window)], centre = mean(piece), part = piece.map { $0 - centre }
            let whole = pairwiseSum(part.map { $0 * $0 }) + 1e-12
            let correlation = lags.map { lag in lag < part.count ? pairwiseSum((0..<part.count - lag).map { part[$0] * part[$0 + lag] }) / whole : 0 }
            var best = 0
            for i in lags.indices where correlation[i] * prior[i] > correlation[best] * prior[best] { best = i }
            centres.append((Double(start) + Double(window) / 2) * step)
            bpm.append(rates[best])
            confidence.append(min(max(correlation[best] / 0.5, 0), 1))
        }
        // A steady song must not jump between 70 and 140.
        let usual = median(bpm)
        for (i, tempo) in bpm.enumerated() {
            for factor in [0.5, 2.0, 2.0 / 3, 1.5] where abs(log2(tempo * factor / usual)) < abs(log2(bpm[i] / usual)) - 0.25 { bpm[i] = tempo * factor }
        }
        if bpm.count >= 3 { bpm = bpm.indices.map { [bpm] i in median(Array(bpm[max(0, i - 1)..<min(bpm.count, i + 2)])) } }
        return (centres, bpm, confidence)
    }

    /// The best chain of beats through the onsets (Ellis 2007), with a period that follows the tempo.
    private func beats(_ onsets: [Double], _ centres: [Double], _ bpm: [Double]) -> [Double] {
        let n = onsets.count, scale = standardDeviation(onsets) + 1e-9, strength = onsets.map { $0 / scale }
        let period = interpolate((0..<n).map { Double($0) * step }, centres, bpm.map { 60 / $0 }).map { $0 / step }
        var score = strength, back = [Int](repeating: -1, count: n)
        for t in 0..<n {
            let p = period[t], high = Int(Double(t) - p / 2)
            if high <= 0 { continue }
            var best = -1, value = -Double.infinity
            for before in max(0, Int(Double(t) - 2 * p))..<high {
                let stretch = log(Double(t - before) / p), candidate = score[before] - 100 * (stretch * stretch)
                if candidate > value { (best, value) = (before, candidate) }
            }
            score[t] = strength[t] + value
            back[t] = best
        }
        func highest(_ from: Int) -> Int { (from..<n).reduce(from) { score[$1] > score[$0] ? $1 : $0 } }
        let tail = n - Int(period[n - 1])
        var t = tail < n ? highest(max(0, tail)) : highest(0), found: [Int] = []
        while t >= 0 { found.append(t); t = back[t] }
        return found.reversed().map { Double($0) * step }.filter { $0 >= 0 && $0 < duration }
    }

    /// Which beat starts the bar, by its bass, assuming four in a bar.
    private func downbeats(_ beats: [Double]) -> (indices: [Int], confidence: Double) {
        let places = beats.map { min(max(Int($0 / step), 0), master["rms"]!.count - 1) }
        let accent = zip(Self.normalised(Self.logged(places.map { master["bass"]![$0] }, 100)), Self.normalised(places.map { master["bassFlux"]![$0] })).map(+)
        let scores = (0..<Self.meter).map { k in
            let own = stride(from: k, to: accent.count, by: Self.meter).map { accent[$0] }
            return own.isEmpty ? 0 : mean(own)
        }
        let best = scores.indices.reduce(0) { scores[$1] > scores[$0] ? $1 : $0 }, spread = standardDeviation(scores) + 1e-9
        return (Array(stride(from: best, to: beats.count, by: Self.meter)), min(max((scores[best] - median(scores)) / (3 * spread + 0.05), 0), 1))
    }

    // MARK: What each beat sounds like

    /// How strong each of the twelve notes is between one time and the next.
    private static func chroma(_ pcm: [Float], _ times: [Double]) -> [[Double]] {
        let size = 4096, hop = 2048, rate = Double(StemMeasure.rate)
        guard pcm.count >= size else { return times.dropLast().map { _ in [Double](repeating: 0, count: 12) } }
        let taper = hanning(size), transform = FourierTransform(size: size), frames = (pcm.count - size) / hop + 1
        let notes: [(bin: Int, note: Int)] = (0...size / 2).compactMap { bin in
            let hertz = Double(bin) * rate / Double(size)
            guard hertz >= 55, hertz <= 4000 else { return nil }
            return (bin, ((Int(even(12 * log2(hertz / 440))) % 12) + 12) % 12)
        }
        let blocks = Slots<[[Double]]>((frames + 127) / 128)
        DispatchQueue.concurrentPerform(iterations: (frames + 127) / 128) { block in
            var real = [Double](repeating: 0, count: size), imaginary = real, squares = [[Double]](repeating: [Double](repeating: 0, count: size / 2 + 1), count: 2)
            var found: [[Double]] = []
            for frame in stride(from: block * 128, to: min(frames, (block + 1) * 128), by: 2) {
                let isPair = frame + 1 < min(frames, (block + 1) * 128)
                for i in 0..<size {
                    real[i] = Double(pcm[frame * hop + i]) * taper[i]
                    imaginary[i] = isPair ? Double(pcm[(frame + 1) * hop + i]) * taper[i] : 0
                }
                real.withUnsafeMutableBufferPointer { re in
                    imaginary.withUnsafeMutableBufferPointer { im in
                        transform.forward(re.baseAddress!, im.baseAddress!)
                        transform.powers(re.baseAddress!, im.baseAddress!) { squares[0][$0] = $1; squares[1][$0] = $2 }
                    }
                }
                for which in 0..<(isPair ? 2 : 1) {
                    var row = [Double](repeating: 0, count: 12)
                    for (bin, note) in notes { row[note] += squares[which][bin].squareRoot() }
                    found.append(row)
                }
            }
            blocks[block] = found
        }
        let rows = blocks.values.flatMap { $0! }, centres = rows.indices.map { (Double($0 * hop) + Double(size) / 2) / rate }
        return zip(times, times.dropFirst()).map { a, b in
            let range = bisectLeft(centres, a)..<max(bisectLeft(centres, a), bisectLeft(centres, b))
            var row = [Double](repeating: 0, count: 12)
            if range.isEmpty { row = rows[min(frames - 1, Int(a * rate / Double(hop)))] } else {
                for i in range { for k in row.indices { row[k] += rows[i][k] } }
                row = row.map { $0 / Double(range.count) }
            }
            let length = pairwiseSum(row.map { $0 * $0 }).squareRoot() + 1e-9
            return row.map { $0 / length }
        }
    }

    private static func columnMeans(_ rows: [[Double]]) -> [Double] {
        var total = [Double](repeating: 0, count: rows[0].count)
        for row in rows { for k in row.indices { total[k] += row[k] } }
        return total.map { $0 / Double(rows.count) }
    }
    private static func columnSpreads(_ rows: [[Double]], _ means: [Double]) -> [Double] {
        columnMeans(rows.map { zip($0, means).map { ($0 - $1) * ($0 - $1) } }).map { $0.squareRoot() }
    }

    private func beatFeatures(_ beats: [Double], _ pcm: [Float]?) -> [[Double]] {
        guard beats.count > 1 else { return [] }
        let times = beats + [beats.last! + median(zip(beats.dropFirst(), beats).map { $0 - $1 })]
        let columns = StemMeasure.bands.map { Self.logged(master[$0.name]!, 100) } + [master["centroid"]!.map { $0 / 4000 }, master["flatness"]!, Self.logged(master["rms"]!, 100)]
        let count = columns[0].count
        var timbre = zip(times, times.dropFirst()).map { a, b in
            let low = min(Int(a / step), count - 1), high = min(count, max(low + 1, Int(b / step)))
            return columns.map { mean($0[low..<high]) }
        }
        let means = Self.columnMeans(timbre), spreads = Self.columnSpreads(timbre, means)
        timbre = timbre.map { row in
            let scaled = row.indices.map { (row[$0] - means[$0]) / (spreads[$0] + 1e-9) }, length = pairwiseSum(scaled.map { $0 * $0 }).squareRoot() + 1e-9
            return scaled.map { $0 / length }
        }
        guard let pcm else { return timbre }
        let half = 2.0.squareRoot()
        return zip(timbre, Self.chroma(pcm, times)).map { ($0 + $1).map { $0 / half } }
    }

    // MARK: Sections

    private static func product(_ a: [Double], _ b: [Double]) -> Double { pairwiseSum(zip(a, b).map { $0 * $1 }) }

    /// Where the music changes: a checkerboard moved along the similarity of nearby beats (Foote).
    private static func novelty(_ rows: [[Double]], _ kernel: Int) -> [Double] {
        let n = rows.count, band = 2 * kernel
        var similar = [Double](repeating: 0, count: n * (2 * band + 1))
        for i in 0..<n { for d in -band...band where rows.indices.contains(i + d) { similar[i * (2 * band + 1) + d + band] = product(rows[i], rows[i + d]) } }
        let taper = linspace(-1, 1, 2 * kernel).map { exp(-0.5 * power($0 / 0.5, 2)) }
        func sign(_ a: Int) -> Double { a < kernel ? -1 : 1 }
        return (0..<n).map { c in
            guard c >= kernel, c < n - kernel else { return 0 }
            var total = 0.0
            for a in 0..<2 * kernel {
                let row = (c + a - kernel) * (2 * band + 1)
                let products: [Double] = (0..<2 * kernel).map { (b: Int) -> Double in
                    let weight: Double = taper[a] * taper[b] * (sign(a) * sign(b))
                    return similar[row + b - a + band] * weight
                }
                total += pairwiseSum(products)
            }
            return max(0, total)
        }
    }

    private struct Section {
        var row: PyDict
        let start, end: Double, beats: (Int, Int), energy, slope, bass, drums: Double, vocal: Double?, novelty: Double
        var tags = PyDict()
    }

    private func sections(_ beats: [Double], _ down: [Int], _ rows: [[Double]], _ vocal: ((Double, Double) -> Double)?) -> [Section] {
        let count = min(beats.count, rows.count), bar = 4 * Self.meter
        let change = Self.novelty(Array(rows[..<count]), min(16, max(4, count / 8)))
        let middle = change.isEmpty ? 0 : median(change), threshold = change.isEmpty ? 0 : middle + median(change.map { abs($0 - middle) })
        let peaks = (count > 2 ? Array(1..<count - 1) : []).filter { change[$0] >= threshold && change[$0] >= change[$0 - 1] && change[$0] > change[$0 + 1] }
        var snapped: [Int] = []
        for peak in peaks.stablySorted({ change[$0] > change[$1] }) {
            let place = down.min { abs($0 - peak) < abs($1 - peak) } ?? peak
            if snapped.allSatisfy({ abs(place - $0) >= bar }), bar <= place, place <= count - bar { snapped.append(place) }
        }
        let bounds = [0] + snapped.sorted() + [count]
        let intensity = master["intensity"]!, bass = Self.normalised(Self.logged(master["bass"]!, 100)), busy = Self.normalised(master["density"] ?? master["flux"]!), bright = Self.normalised(master["centroid"]!)
        let highest = change.max() ?? 0
        return zip(bounds, bounds.dropFirst()).enumerated().map { index, edge in
            let (a, b) = edge, start = index == 0 ? 0 : beats[a], end = b < count ? beats[b] : Double(intensity.count) * step
            let low = min(Int(start / step), intensity.count - 1), high = min(intensity.count, max(low + 1, Int(end / step))), piece = intensity[low..<high]
            func level(_ values: [Double]) -> Double { pyRound(mean(values[low..<high]), 3) }
            let energy = level(intensity), slope = piece.count > 3 ? pyRound(Self.slope(piece) * Double(piece.count), 3) : 0
            let (depth, drums, light) = (level(bass), level(busy), level(bright)), voice = vocal.map { pyRound($0(start, end), 3) }, turn = a != 0 ? pyRound(change[a] / (highest + 1e-9), 3) : 1
            let row = PyDict([("index", .int(index)), ("start", .float(pyRound(start, 3))), ("end", .float(pyRound(end, 3))), ("beats", [.int(a), .int(b)]), ("energy", .float(energy)), ("energySlope", .float(slope)),
                              ("bass", .float(depth)), ("drums", .float(drums)), ("brightness", .float(light)), ("vocal", voice.map(PyValue.float) ?? .none), ("novelty", .float(turn))])
            return Section(row: row, start: pyRound(start, 3), end: pyRound(end, 3), beats: (a, b), energy: energy, slope: slope, bass: depth, drums: drums, vocal: voice, novelty: turn)
        }
    }

    /// The slope of the straight line through values one apart.
    private static func slope(_ values: ArraySlice<Double>) -> Double {
        let centre = Double(values.count - 1) / 2, level = mean(values)
        var above = 0.0, below = 0.0
        for (i, value) in values.enumerated() { let x = Double(i) - centre; above += x * (value - level); below += x * x }
        return above / below
    }

    /// Sections that sound alike share a letter.
    private static func label(_ sections: inout [Section], _ rows: [[Double]]) {
        var labels: [Int] = [], next = 0
        for i in sections.indices {
            var best: Int?, score = 0.0
            let (a, b) = sections[i].beats
            for j in 0..<i {
                let (c, d) = sections[j].beats, ratio = Double(min(b - a, d - c)) / Double(max(b - a, d - c))
                if ratio < 0.6 { continue }
                let shared = min(b - a, d - c), alike = shared > 0 ? mean((0..<shared).map { product(rows[c + $0], rows[a + $0]) }) : 0
                if alike > score { (best, score) = (j, alike) }
            }
            if let best, score >= 0.72 {
                labels.append(labels[best])
                sections[i].row["repeats"] = .int(best)
                sections[i].row["repeatSimilarity"] = .float(pyRound(score, 3))
            } else { labels.append(next); next += 1 }
            sections[i].row["label"] = .str(String(UnicodeScalar(UInt8(65 + labels[i] % 26))) + (labels[i] < 26 ? "" : String(labels[i] / 26)))
        }
    }

    private static func describe(_ sections: inout [Section]) {
        let energies = sections.map(\.energy), high = percentile(energies, 75), low = percentile(energies, 30), usual = median(energies)
        func share(_ value: Double) -> PyValue { .float(pyRound(min(max(value, 0), 1), 2)) }
        for i in sections.indices {
            let it = sections[i], before = i > 0 ? sections[i - 1] : nil, after = i + 1 < sections.count ? sections[i + 1] : nil
            var tags = PyDict()
            if it.energy <= low, it.drums < 0.45 { tags["quiet"] = share((low - it.energy) / (low + 1e-9) + 0.5) }
            if let vocal = it.vocal, vocal < 0.15 { tags["instrumental"] = .float(pyRound(1 - vocal / 0.15, 2)) }
            if it.slope > 0.12, let after, after.energy > it.energy { tags["build"] = share(it.slope / 0.4) }
            if let before, it.energy - before.energy > 0.12, it.bass > 0.45 { tags["drop"] = share((it.energy - before.energy) / 0.3) }
            if let before, before.energy - it.energy > 0.12, it.bass < before.bass { tags["breakdown"] = share((before.energy - it.energy) / 0.3) }
            if it.energy >= high { tags["peak"] = share((it.energy - high) / (1 - high + 1e-9) + 0.5) }
            if i == 0, it.energy < usual { tags["intro"] = 0.6 }
            if i == sections.count - 1, it.energy < usual { tags["outro"] = 0.6 }
            sections[i].tags = tags
            sections[i].row["tags"] = .dict(tags)
        }
    }

    // MARK: The document

    private static let parts = ["bass": "bass", "drums": "drums", "percussion": "drums", "vocals": "lead", "backing-vocals": "backing", "instrument": "instrument", "accompaniment": "instrument"]

    private func document(_ evidence: MusicEvidence, _ timeline: PyValue?, _ pcm: [Float]?) -> PyValue {
        let onsets = onsets(), (centres, bpm, sureness) = tempo(onsets), beats = beats(onsets, centres, bpm), (down, barSureness) = downbeats(beats)
        var rows = beatFeatures(beats, pcm)
        // `numpy.arange(0, duration, step)`
        func clock(_ step: Double) -> [Double] { (0..<Int((duration / step).rounded(.up))).map { Double($0) * step } }
        let times = clock(Self.grid)
        func places(_ count: Int, _ offset: Int = 0) -> [Double] { (0..<count).map { Double($0) * step + Double(offset) / 1e6 } }

        // How loud each group of instruments is, on the shared grid.
        var groups: [(name: String, values: [Double], providers: [String])] = []
        for source in evidence.sources {
            guard let name = Self.parts[source.track.role], let level = source.measure.values["intensity"], !level.isEmpty else { continue }
            let drive = interpolate(times, places(level.count, source.track.offset), level.map(Double.init), left: 0, right: 0)
            if let known = groups.firstIndex(where: { $0.name == name }) {
                groups[known].values = zip(groups[known].values, drive).map { max($0, $1) }
                groups[known].providers.append(source.track.id)
            } else { groups.append((name, drive, [source.track.id])) }
        }
        if !groups.isEmpty, !rows.isEmpty {
            let ends = Array(beats.dropFirst()) + [beats.last! + 0.5]
            let sampled = groups.map { group -> [Double] in
                var running = [0.0]
                for value in group.values { running.append(running.last! + value) }
                return rows.indices.map { i in
                    let a = bisectLeft(times, beats[i]), b = bisectLeft(times, ends[i])
                    return (running[b] - running[a]) / Double(max(1, b - a))
                }
            }
            let table = rows.indices.map { i in sampled.map { $0[i] } }, means = Self.columnMeans(table), spreads = Self.columnSpreads(table, means)
            rows = rows.indices.map { i in
                let own = table[i].indices.map { (table[i][$0] - means[$0]) / (spreads[$0] + 0.16) }, length = pairwiseSum(own.map { $0 * $0 }).squareRoot()
                return rows[i].map { $0 * 0.90 } + own.map { 0.44 * $0 / max(1, length) }
            }
        }

        // Where someone sings: the performance if it is known, else the voice's own stem.
        var singing: (times: [Double], values: [Double])?
        let events = timeline?["events"]?.listValue ?? []
        if !events.isEmpty {
            let fine = clock(0.01)
            var values = [Double](repeating: 0, count: fine.count)
            for event in events { for i in Self.range(fine, event) { values[i] = 1 } }
            singing = (fine, values)
        } else if let voice = evidence.sources.first(where: { $0.track.role == "vocals" }) {
            let values = voice.measure.values["activity"]!.map { $0 > 0.3 ? 1.0 : 0 }
            singing = (places(values.count, voice.track.offset), values)
        }
        var share: ((Double, Double) -> Double)?
        if let singing {
            var running = [0.0]
            for value in singing.values { running.append(running.last! + value) }
            share = { [running] a, b in
                let i = bisectLeft(singing.times, a), j = bisectLeft(singing.times, b)
                return (running[j] - running[i]) / Double(max(1, j - i))
            }
        }
        var sections = sections(beats, down, rows, share)
        Self.label(&sections, rows)
        Self.describe(&sections)

        // Curves.
        let frames = places(master["rms"]!.count)
        func rounded(_ values: [Double]) -> PyValue { .list(values.map { .float(npRound($0, 3)) }) }
        func onGrid(_ values: [Double]) -> PyValue { rounded(interpolate(times, frames, values)) }
        var channels = PyDict([("energy", onGrid(master["intensity"]!)), ("bass", onGrid(Self.normalised(Self.logged(master["bass"]!, 100))))])
        var methods = PyDict([("energy", "master smoothed RMS intensity"), ("bass", "master 65-160 Hz band, log, normalised")])
        if let drums = evidence.sources.first(where: { ["drums", "percussion"].contains($0.track.role) }) {
            let level = drums.measure.values["intensity"]!.map(Double.init)
            channels["drums"] = rounded(interpolate(times, places(level.count, drums.track.offset), level))
            methods["drums"] = .str("drums stem \(drums.track.id) intensity")
        } else {
            channels["drums"] = onGrid(Self.normalised(master["density"] ?? master["flux"]!))
            methods["drums"] = "master transient density"
        }
        channels["brightness"] = onGrid(Self.normalised(master["centroid"]!))
        methods["brightness"] = "master spectral centroid, normalised"
        var tension = times.map { _ in 0.0 }, pulse = tension, barPulse = tension
        for section in sections {
            guard let build = section.tags["build"]?.number else { continue }
            let range = bisectLeft(times, section.start)..<bisectLeft(times, section.end)
            for (i, x) in zip(range, linspace(0, 1, range.count)) { tension[i] = power(x, 1.5) * build }
        }
        let bars = Set(down)
        for (index, beat) in beats.enumerated() {
            let first = Int(beat / Self.grid)
            for i in first..<max(first, min(times.count, first + 10)) {
                pulse[i] = max(pulse[i], exp(-Double(i - first) * Self.grid / 0.12))
                if bars.contains(index) { barPulse[i] = max(barPulse[i], exp(-Double(i - first) * Self.grid / 0.25)) }
            }
        }
        for (name, values, method) in [("tension", tension, "build sections, rising ramp"), ("beatPulse", pulse, "120 ms decay after each beat"), ("downbeatPulse", barPulse, "250 ms decay after each downbeat")] {
            channels[name] = rounded(values)
            methods[name] = .str(method)
        }
        for group in groups {
            channels[group.name] = rounded(group.values)
            methods[group.name] = .str("aligned stem intensity: " + group.providers.joined(separator: ", "))
        }
        for i in sections.indices {
            let range = bisectLeft(times, sections[i].start)..<bisectLeft(times, sections[i].end)
            sections[i].row["arrangement"] = .dict(PyDict(range.isEmpty ? [] : groups.map { ($0.name, .float(pyRound(mean($0.values[range]), 3))) }))
            let near = centres.indices.filter { centres[$0] >= sections[i].start && centres[$0] < sections[i].end }
            if !near.isEmpty {
                sections[i].row["bpm"] = .float(pyRound(median(near.map { bpm[$0] }), 2))
                sections[i].row["rhythmicConfidence"] = .float(pyRound(median(near.map { sureness[$0] }), 3))
            }
        }
        if let singing {
            channels["vocalActivity"] = rounded(interpolate(times, singing.times, singing.values))
            methods["vocalActivity"] = timeline != nil ? "acoustic vocal events" : "vocal stem gated RMS"
        }
        if let timeline {
            let heard = timeline["channels"], pitch = (heard?["f0"]?.listValue ?? []).map { $0.number ?? 0 }
            let origin = heard?["origin"]?.number ?? 0, hop = heard?["hop"]?.number ?? 0.01
            if pitch.count(where: { $0 > 0 }) > 20 {
                let known = pitch.indices.map { origin + Double($0) * hop }, near = times.map { min(bisectLeft(known, $0), pitch.count - 1) }
                channels["vocalPitch"] = .list(DirectorInputs.pitchCurve(near.map { pitch[$0] }, near.map { pitch[$0] > 0 }, Self.grid).map(PyValue.float))
                methods["vocalPitch"] = "YIN F0, local register and isolated octave guard"
            }
            var wordless = times.map { _ in 0.0 }
            for event in events where event["unlabelled"]?.truthy == true { for i in Self.range(times, event) { wordless[i] = 1 } }
            channels["unlabelledVocal"] = .list(wordless.map(PyValue.float))
            methods["unlabelledVocal"] = "acoustic events without a linked word"
        }

        var happenings = beats.map { ($0, PyDict([("kind", "beat"), ("time", .float(pyRound($0, 3)))])) } + down.map { (beats[$0], PyDict([("kind", "downbeat"), ("time", .float(pyRound(beats[$0], 3)))])) }
        for section in sections.dropFirst() {
            let kind = section.tags.contains("drop") ? "drop" : section.tags.contains("breakdown") ? "breakdown" : section.energy > 0 ? "lift" : "cut"
            happenings.append((section.start, PyDict([("kind", "transition"), ("subtype", .str(kind)), ("time", .float(section.start)), ("strength", .float(section.novelty))])))
        }
        let ordered = happenings.map(\.1).stablySorted { $0["time"]!.number! < $1["time"]!.number! }
        let usual = beats.count > 2 ? median(zip(beats.dropFirst(), beats).map { 60 / ($0 - $1) }) : 0
        let local = centres.indices.map { i in PyValue.dict(PyDict([("time", .float(pyRound(centres[i], 2))), ("bpm", .float(pyRound(bpm[i], 2))), ("confidence", .float(pyRound(sureness[i], 2)))])) }
        return .dict(PyDict([
            ("schema", "protoke.music-structure/1"), ("version", .int(Self.version)), ("clock", "master seconds"), ("duration", .float(pyRound(duration, 3))), ("grid", .float(Self.grid)),
            ("tempo", .dict(PyDict([("bpm", usual != 0 ? .float(pyRound(usual, 2)) : .none), ("local", .list(local)),
                                    ("variable", .bool(bpm.count > 2 && percentile(bpm, 90) / max(percentile(bpm, 10), 1e-9) > 1.08)), ("method", "windowed onset autocorrelation, DP beat tracking")]))),
            ("meter", .dict(PyDict([("beatsPerBar", 4), ("downbeatConfidence", .float(pyRound(barSureness, 2))), ("method", "bass accent phase at beats (assumes 4)")]))),
            ("sections", .list(sections.map { .dict($0.row) })), ("events", .list(ordered.map(PyValue.dict))), ("channels", .dict(channels)), ("methods", .dict(methods)),
            ("provenance", .dict(PyDict([("evidence", .str(evidence.master.signature)), ("acoustic", .bool(timeline != nil)),
                                         ("sources", .list(evidence.sources.map { .dict(PyDict([("id", .str($0.track.id)), ("role", .str($0.track.role)), ("offsetUs", .int($0.track.offset))])) }))]))),
        ]))
    }

    private static func range(_ times: [Double], _ event: PyValue) -> Range<Int> {
        let low = bisectLeft(times, event["start"]?.number ?? 0)
        return low..<max(low, bisectLeft(times, event["end"]?.number ?? 0))
    }
}
