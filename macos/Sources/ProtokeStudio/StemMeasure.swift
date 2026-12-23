import Foundation
import ProtokeDirector
import ProtokeNumerics

/// `stem_evidence.features` and `events`: how loud, bright, voiced and busy one
/// stem is, frame by frame on the master's clock, and what happens in it.
///
/// Values are kept in single precision as the reference keeps them. They agree
/// with it to rounding, not bit for bit: NumPy transforms in single precision.
struct StemMeasure {
    static let rate = 24_000
    /// Part of every cached measurement's name. Change it with the arithmetic below.
    static let version = 1
    static let bands: [(name: String, low: Double, high: Double)] = [
        ("sub", 25, 65), ("bass", 65, 160), ("lowMid", 160, 400), ("mid", 400, 1800), ("highMid", 1800, 3600), ("treble", 3600, 7500), ("presence", 7500, 11_500),
    ]
    static let fields = ["peak", "rms", "centroid", "bandwidth", "rolloff", "flatness", "flux", "pitchHz", "pitchConfidence", "harmonic", "bassFlux", "trebleFlux"]
        + bands.map(\.name) + ["energy", "loudnessDBFS", "activity", "intensity", "localTempo", "rhythmConfidence", "dynamics", "frication"]

    var values: [String: [Float]]
    private(set) var events: [PyValue] = []

    init(values: [String: [Float]], events: [PyValue]) { (self.values, self.events) = (values, events) }

    /// - cancelled: asked between blocks, so a long song can be stopped.
    init(_ pcm: [Float], hop: Int, role: String, cancelled: @Sendable () -> Bool = { false }) throws {
        let count = 1 + pcm.count / hop
        let block = 512, blocks = (count + block - 1) / block
        // Each block of frames is measured on its own core, into its own place.
        let results = Slots<[String: [Float]]>(blocks)
        let spectrum = Spectrum(), pitch = role == "vocals" || role == "bass" ? Pitch(vocal: role == "vocals") : nil
        DispatchQueue.concurrentPerform(iterations: blocks) { index in
            if cancelled() { return }
            let frames = index * block..<min(count, (index + 1) * block)
            var part = spectrum.measure(pcm, frames, hop)
            pitch?.measure(pcm, frames, hop, &part)
            results[index] = part
        }
        if cancelled() { throw CancellationError() }
        values = [:]
        for name in Self.fields { values[name] = [Float](repeating: 0, count: count) }
        for (index, part) in results.values.enumerated() {
            for (name, piece) in part! { values[name]!.replaceSubrange(index * block..<index * block + piece.count, with: piece) }
        }

        let step = Double(hop) / Double(Self.rate), rms = values["rms"]!
        let energy = Self.smooth(rms, step), confidence = values["pitchConfidence"]!, flatness = values["flatness"]!
        let reference = Float(max(0.035, Double(Self.quantile(energy, 0.95))))
        let activity = Self.smooth(rms.map { min(max(($0 - 0.005) / 0.025, 0), 1) }, step, 0.04, 0.18)
        values["energy"] = energy
        values["loudnessDBFS"] = Self.smooth(rms, step, 0.15, 0.38).map { max(-90, 20 * log10(max($0, 0.00003))) }
        values["activity"] = activity
        values["intensity"] = energy.map { min(max($0 / reference, 0), 1) }
        values["harmonic"] = zip(confidence, flatness).map { $0 * (1 - $1) }
        values["dynamics"] = energy.indices.map { abs(energy[$0] - ($0 > 0 ? energy[$0 - 1] : 0)) }
        values["frication"] = activity.indices.map { activity[$0] * flatness[$0] * (1 - confidence[$0]) }
    }

    /// How far the pitch moved since the frame before: the one field that is kept in double precision.
    var pitchMovement: [Double] {
        let pitches = values["pitchHz"]!.map(Double.init)
        return pitches.indices.map { $0 > 0 && pitches[$0 - 1] > 0 && pitches[$0] > 0 ? abs(pitches[$0] - pitches[$0 - 1]) : 0 }
    }

    static func smooth(_ samples: [Float], _ step: Double, _ attack: Double = 0.07, _ release: Double = 0.30) -> [Float] {
        let up = 1 - exp(-step / max(0.001, attack)), down = 1 - exp(-step / max(0.001, release))
        var value = 0.0
        return samples.map { sample in
            value += (Double(sample) - value) * (Double(sample) > value ? up : down)
            return Float(value)
        }
    }

    static func quantile(_ values: [Float], _ q: Double) -> Float { Float(percentile(values.map(Double.init), q * 100)) }

    // MARK: Spectra

    private final class Spectrum: Sendable {
        static let window = 1024, size = 2048, bins = 1025
        let transform = FourierTransform(size: size)
        let taper: [Double], frequencies: [Double], ranges: [(String, Range<Int>)], scale: Float

        init() {
            let taper = hanning(Self.window).map { Float($0) }
            self.taper = taper.map(Double.init)
            scale = Float(pairwiseSum(self.taper))
            let frequencies = (0..<Self.bins).map { Double($0) * Double(StemMeasure.rate) / Double(Self.size) }
            self.frequencies = frequencies
            func range(_ low: Double, _ high: Double) -> Range<Int> { bisectLeft(frequencies, low)..<bisectLeft(frequencies, high) }
            ranges = StemMeasure.bands.map { ($0.name, range($0.low, $0.high)) }
                + [("bassFlux", range(25, 160)), ("trebleFlux", bisectLeft(frequencies, 3600)..<Self.bins)]
        }

        func measure(_ pcm: [Float], _ frames: Range<Int>, _ hop: Int) -> [String: [Float]] {
            let bins = Self.bins, count = frames.count
            var part: [String: [Float]] = [:]
            var peak = [Float](repeating: 0, count: count), rms = peak, centroid = peak, bandwidth = peak, rolloff = peak, flatness = peak, flux = peak
            var levels = ranges.map { _ in [Float](repeating: 0, count: count) }
            // One frame more than asked for: what changed since the frame before.
            let first = max(0, frames.lowerBound - 1), total = frames.upperBound - first
            var spectra = [Float](repeating: 0, count: total * bins)
            var real = [Double](repeating: 0, count: Self.size), imaginary = real
            pcm.withUnsafeBufferPointer { pcm in
                for pair in stride(from: 0, to: total, by: 2) {
                    for i in real.indices { real[i] = 0; imaginary[i] = 0 }
                    for (offset, isSecond) in [(0, false), (1, true)] where pair + offset < total {
                        let start = (first + pair + offset) * hop - Self.window / 2
                        for i in max(0, -start)..<max(max(0, -start), min(Self.window, pcm.count - start)) {
                            let value = Double(Float(Double(pcm[start + i]) * taper[i]))
                            if isSecond { imaginary[i] = value } else { real[i] = value }
                        }
                    }
                    real.withUnsafeMutableBufferPointer { re in
                        imaginary.withUnsafeMutableBufferPointer { im in
                            transform.forward(re.baseAddress!, im.baseAddress!)
                            transform.powers(re.baseAddress!, im.baseAddress!) { bin, a, b in
                                spectra[pair * bins + bin] = Float(a.squareRoot()) / scale
                                if pair + 1 < total { spectra[(pair + 1) * bins + bin] = Float(b.squareRoot()) / scale }
                            }
                        }
                    }
                }
                for frame in frames {
                    let at = frame - frames.lowerBound, start = frame * hop - Self.window / 2
                    var highest: Float = 0, sum = 0.0
                    for i in max(0, start)..<max(max(0, start), min(pcm.count, start + Self.window)) {
                        highest = max(highest, abs(pcm[i]))
                        sum += Double(pcm[i]) * Double(pcm[i])
                    }
                    peak[at] = highest
                    rms[at] = Float((sum / Double(Self.window)).squareRoot())
                    spectra.withUnsafeBufferPointer { spectra in
                        let row = (frame - first) * bins, before = frame > 0 ? row - bins : nil
                        var total = 0.0, moment = 0.0, logs = 0.0
                        for i in 0..<bins {
                            let power = Double(spectra[row + i] * spectra[row + i])
                            total += power
                            moment += power * frequencies[i]
                            logs += Double(log(Float(power) + 1e-12))
                        }
                        let safe = max(total, 1e-12), centre = moment / safe, target = Float(total) * 0.85
                        var spread = 0.0, running: Float = 0, below = 0, change = 0.0
                        for i in 0..<bins {
                            let single = spectra[row + i] * spectra[row + i], distance = frequencies[i] - centre
                            spread += Double(single) * distance * distance
                            running += single
                            if running < target { below += 1 }
                            let rise = Double(max(0, spectra[row + i] - (before.map { spectra[$0 + i] } ?? 0)))
                            change += rise * rise
                        }
                        centroid[at] = Float(centre)
                        bandwidth[at] = Float((spread / safe).squareRoot())
                        rolloff[at] = Float(frequencies[min(below, bins - 1)])
                        flatness[at] = Float(exp(logs / Double(bins)) / (total / Double(bins) + 1e-12))
                        flux[at] = Float(change.squareRoot())
                        for (index, (_, range)) in ranges.enumerated() {
                            var sum = 0.0
                            for i in range {
                                let value = index < StemMeasure.bands.count ? spectra[row + i] : max(0, spectra[row + i] - (before.map { spectra[$0 + i] } ?? 0))
                                sum += Double(value * value)
                            }
                            levels[index][at] = Float(sum.squareRoot())
                        }
                    }
                }
            }
            (part["peak"], part["rms"], part["centroid"], part["bandwidth"], part["rolloff"], part["flatness"], part["flux"]) = (peak, rms, centroid, bandwidth, rolloff, flatness, flux)
            for (index, (name, _)) in ranges.enumerated() { part[name] = levels[index] }
            return part
        }
    }

    /// Normalised autocorrelation over 72 ms. It says how periodic a voice or a
    /// bass is, not which note is played.
    private final class Pitch: Sendable {
        static let window = 1728, down = 4, size = 1024
        let transform = FourierTransform(size: size), low: Int, high: Int
        init(vocal: Bool) { (low, high) = vocal ? (7, 86) : (20, 171) }

        func measure(_ pcm: [Float], _ frames: Range<Int>, _ hop: Int, _ part: inout [String: [Float]]) {
            let length = Self.window / Self.down, count = frames.count, rms = part["rms"]!
            var hertz = [Float](repeating: 0, count: count), confidence = hertz
            var real = [Double](repeating: 0, count: Self.size), imaginary = real, x = [Double](repeating: 0, count: length), summed = [Double](repeating: 0, count: length + 1)
            var correlation = [Double](repeating: 0, count: high - low + 1)
            for frame in frames {
                let at = frame - frames.lowerBound, start = frame * hop - Self.window / 2
                // Too quiet to have a pitch, whatever the correlation says.
                guard rms[at] >= 0.008 else { continue }
                var total = 0.0
                for i in 0..<length {
                    let place = start + i * Self.down
                    x[i] = pcm.indices.contains(place) ? Double(pcm[place]) : 0
                    total += x[i]
                }
                let centre = total / Double(length)
                for i in 0..<Self.size { real[i] = i < length ? x[i] - centre : 0; imaginary[i] = 0 }
                for i in 0..<length { x[i] = real[i]; summed[i + 1] = summed[i] + x[i] * x[i] }
                real.withUnsafeMutableBufferPointer { re in
                    imaginary.withUnsafeMutableBufferPointer { im in
                        transform.forward(re.baseAddress!, im.baseAddress!)
                        for i in 0..<Self.size { re[i] = re[i] * re[i] + im[i] * im[i]; im[i] = 0 }
                        // The spectrum is real and even, so its forward transform is the inverse one.
                        transform.forward(re.baseAddress!, im.baseAddress!)
                    }
                }
                for (i, lag) in (low...high).enumerated() {
                    let norm = (summed[length - lag] * (summed[length] - summed[lag])).squareRoot()
                    correlation[i] = real[lag] / Double(Self.size) / max(norm, 1e-8)
                }
                func isPeak(_ i: Int) -> Bool { correlation[i] >= correlation[i - 1] && correlation[i] > correlation[i + 1] }
                let inner = 1..<correlation.count - 1
                let least = max(0.60, inner.reduce(0.0) { isPeak($1) ? max($0, correlation[$1]) : $0 } * 0.92)
                guard let index = inner.first(where: { isPeak($0) && correlation[$0] >= least }) else { continue }
                let (left, middle, right) = (correlation[index - 1], correlation[index], correlation[index + 1])
                let refine = min(max(0.5 * (left - right) / min(-1e-7, left - 2 * middle + right), -0.5), 0.5)
                hertz[at] = Float(Double(StemMeasure.rate) / Double(Self.down) / (Double(low + index) + refine))
                confidence[at] = Float(min(max(middle, 0), 1))
            }
            part["pitchHz"] = hertz
            part["pitchConfidence"] = confidence
        }
    }

    // MARK: Events

    /// Finds what happens in the stem, and adds the density and tempo that follow from it.
    mutating func findEvents(id: String, role: String, offset: Int, step: Int, duration: Int) {
        var rows: [(time: Int, kind: String, row: PyValue)] = []
        func add(_ kind: String, _ i: Int, _ strength: Double, _ confidence: Double, _ method: String, _ end: Int? = nil) {
            let time = i * step + offset, until = end.map { min(duration, $0 * step + offset) }
            guard time >= 0, time < duration, until.map({ $0 > time }) ?? true else { return }
            rows.append((time, kind, .dict(PyDict([
                ("kind", .str(kind)), ("time", .int(time)), ("duration", .int(until.map { $0 - time } ?? 0)), ("stem", .str(id)),
                ("strength", .float(pyRound(min(max(strength, 0), 1), 4))), ("confidence", .float(pyRound(confidence, 3))), ("method", .str(method)),
            ]))))
        }
        let count = values["rms"]!.count, seconds = Double(step) / 1e6
        for (kind, field, floor) in [("transient", "flux", 0.008), ("bass-impact", "bassFlux", 0.006), ("high-impact", "trebleFlux", 0.006)] {
            let level = values[field]!, threshold = max(floor, Double(Self.quantile(level, 0.88)) * 1.65), single = Float(threshold)
            var selected: [Int] = []
            for i in 0..<count where level[i] >= single && level[i] >= (i > 0 ? level[i - 1] : 0) && level[i] > (i + 1 < count ? level[i + 1] : 0) {
                if let last = selected.last, Double(i - last) < 85_000 / Double(step) {
                    if level[i] > level[last] { selected[selected.count - 1] = i }
                } else { selected.append(i) }
            }
            for i in selected { add(kind, i, Double(level[i]) / max(0.045, threshold * 2.2), 0.82, "spectral-flux") }
            guard kind == "transient" else { continue }
            var counts = [Float](repeating: 0, count: count)
            for i in selected { counts[i] = 1 }
            let perSecond = Float(1e6 / Double(step))
            values["density"] = Self.smooth(counts, seconds, 0.35, 0.55).map { $0 * perSecond * 0.35 }
            guard ["master", "drums", "percussion"].contains(role), selected.count > 2 else { continue }
            for i in 1..<selected.count - 1 {
                let (a, b, c) = (selected[i - 1], selected[i], selected[i + 1]), before = (b - a) * step, after = (c - b) * step
                guard (310_000...1_000_000).contains(before), Double(abs(before - after)) <= Double(before) * 0.12 else { continue }
                add("beat-candidate", b, 0.65, 0.56, "similar-neighbour-intervals")
                for j in a..<c { values["localTempo"]![j] = Float(120_000_000 / Double(before + after)); values["rhythmConfidence"]![j] = 0.56 }
            }
        }
        let activity = values["activity"]!, intensity = values["intensity"]!, isVoice = role == "vocals" || role == "backing-vocals"
        var cursor = 0, at = 0
        func silence(until end: Int) { if (end - cursor) * step >= 300_000 { add("silence", cursor, 1, 0.84, "gated-rms", end) } }
        while at < count {
            guard activity[at] > 0.3 else { at += 1; continue }
            let start = at
            while at < count, activity[at] > 0.3 { at += 1 }
            if (at - start) * step >= 90_000 {
                add(isVoice ? "vocal-entrance" : "entrance", start, Double(activity[start..<at].max()!), 0.73, "gated-rms")
                add(isVoice ? "vocal-release" : "release", at, 0.6, 0.65, "gated-rms")
            }
            if (at - start) * step >= 650_000 { add("sustained", start, mean(intensity[start..<at].map(Double.init)), 0.66, "gated-rms", at) }
            silence(until: start)
            cursor = at
        }
        silence(until: count)
        events = rows.stablySorted { ($0.time, $0.kind) < ($1.time, $1.kind) }.map(\.row)
    }
}

/// Results that several cores fill in, each its own place.
final class Slots<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value?]
    init(_ count: Int) { storage = .init(repeating: nil, count: count) }
    subscript(index: Int) -> Value? {
        get { lock.withLock { storage[index] } }
        set { lock.withLock { storage[index] = newValue } }
    }
    var values: [Value?] { lock.withLock { storage } }
}
