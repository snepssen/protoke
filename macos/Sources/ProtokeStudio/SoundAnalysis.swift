import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeVoice

/// The waveform, equaliser bands and beats of a song (`audio_visuals.analyse`),
/// for a waveform or party effect chosen after the song was prepared.
enum SoundAnalysis {
    static let rate = 16_000, waveRate = 50, bandRate = 20, size = 1024
    static let edges = (0...22).map { pyRoundInt(65 * power(7400.0 / 65, Double($0) / 22) * Double(size) / Double(rate)) }

    /// In the form the prepared song's document keeps it.
    static func measure(_ samples: [Int16], voice: [Int16]?, spectrum: Bool, party: Bool, bpm: Double?) -> PyDict {
        let hop = rate / waveRate
        let peaks = stride(from: 0, to: samples.count, by: hop).map { start in
            samples[start..<min(samples.count, start + hop)].reduce(0) { max($0, abs(Int($1))) }
        }
        let scale = Double(max(1200, peaks.max() ?? 0))
        let frames = spectrum ? spectra(samples) : []
        let voices = spectrum ? voice.map { vocalBands(frames, spectra($0)) } : nil
        var strength: [(Double, Double)] = [], beats: [Double] = []
        if party || spectrum {
            // Averaged before the rate is reduced, so bass transients stay in the envelope.
            let step = 5
            let reduced = stride(from: 0, to: samples.count, by: step).map { start in
                Double(samples[start..<min(samples.count, start + step)].reduce(0) { $0 + Int($1) }) / Double(32768 * step)
            }
            (strength, beats) = timeline(reduced, Double(rate) / Double(step), bpm)
        }
        return PyDict([
            ("duration", .float(Double(samples.count) / Double(rate))), ("waveform", .list(peaks.map { .int(pyRoundInt(Double($0) / scale * 100)) })),
            ("bands", .list(shaped(frames).map { .list($0.map(PyValue.int)) })), ("strength", .list(strength.map { [.float($0.0), .float($0.1)] })),
            ("beats", .list(beats.map(PyValue.float))), ("beatOffset", 0), ("origin", 0.0), ("vocals", voices.map { .list($0.map(PyValue.int)) } ?? .none),
            ("motion", party ? PartyMotion(strength: strength, beats: beats).value : .none),
        ])
    }

    // MARK: Bands

    private static let window = (0..<size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1)) }
    private static let order = (0..<size).map { i in (0..<10).reduce(0) { $0 | ((i >> $1) & 1) << (9 - $1) } }
    private static let turns = (0..<size / 2).map { (cos(-2 * Double.pi * Double($0) / Double(size)), sin(-2 * Double.pi * Double($0) / Double(size))) }

    /// The loudest bin of each band, 20 times a second.
    private static func spectra(_ samples: [Int16]) -> [[Double]] {
        var real = [Double](repeating: 0, count: size), imaginary = real
        return stride(from: 0, to: samples.count, by: rate / bandRate).map { centre in
            let start = centre - size / 2
            for (place, index) in order.enumerated() {
                let at = start + index
                real[place] = samples.indices.contains(at) ? Double(samples[at]) * window[index] : 0
                imaginary[place] = 0
            }
            var width = 2
            while width <= size {
                let half = width / 2, stride = size / width
                for offset in Swift.stride(from: 0, to: size, by: width) {
                    for i in 0..<half {
                        let (c, s) = turns[i * stride], a = offset + i, b = a + half
                        let x = c * real[b] - s * imaginary[b], y = c * imaginary[b] + s * real[b]
                        real[b] = real[a] - x; imaginary[b] = imaginary[a] - y
                        real[a] += x; imaginary[a] += y
                    }
                }
                width *= 2
            }
            return zip(edges, edges.dropFirst()).map { low, high in
                (low..<max(low + 1, high)).map { hypot(real[$0], imaginary[$0]) }.max()!
            }
        }
    }

    private static func shaped(_ frames: [[Double]]) -> [[Int]] {
        guard let first = frames.first else { return [] }
        let references = first.indices.map { band in
            max(7000, frames.map { $0[band] }.sorted()[Int(0.94 * Double(frames.count - 1))])
        }
        var previous = first.map { _ in 0.0 }
        return frames.map { frame in
            for (i, value) in frame.enumerated() {
                let target = min(1, power(max(0, value / references[i] - 0.025), 0.6))
                previous[i] += (target - previous[i]) * (target > previous[i] ? 0.64 : 0.28)
            }
            return previous.map { pyRoundInt($0 * 100) }
        }
    }

    /// The midrange bands that are mostly the voice, as bits.
    private static func vocalBands(_ mix: [[Double]], _ voice: [[Double]]) -> [Int] {
        var previous = 0
        return mix.enumerated().map { index, frame in
            var mask = 0
            for (band, (total, vocal)) in zip(frame, index < voice.count ? voice[index] : []).enumerated() {
                let threshold = previous & 1 << band != 0 ? 0.42 : 0.59
                if (185...4200).contains(Equaliser.frequencies[band]), vocal > max(2600, total * threshold) { mask |= 1 << band }
            }
            previous = mask
            return mask
        }
    }

    // MARK: Beats

    /// How strongly the picture should move, 80 times a second, and the beats (`video_effects.party_timeline`).
    static func timeline(_ samples: [Double], _ sampleRate: Double, _ bpm: Double?) -> ([(Double, Double)], [Double]) {
        let hop = max(1, pyRoundInt(sampleRate / 80)), rate = sampleRate / Double(hop)
        let levels = (0..<samples.count / hop).map { frame in
            (pySum(samples[frame * hop..<(frame + 1) * hop].lazy.map { $0 * $0 }) / Double(hop)).squareRoot()
        }
        guard !levels.isEmpty else { return ([], []) }
        let onsets = Tempo.onsets(levels, rate)
        let beats = onsets.isEmpty ? [] : beats(onsets, rate, bpm)
        let attack = 1 - exp(-1 / (rate * 0.18)), release = 1 - exp(-1 / (rate * 0.36))
        var level = 0.0
        let envelope = levels.map { value in
            level += (value - level) * (value > level ? attack : release)
            return level
        }
        let reference = max(0.01, envelope.sorted()[Int(Double(envelope.count) * 0.90)])
        var strength: [(Double, Double)] = [], next = 0, rhythm = 0.0, last = (at: -rate * 2, tempo: 0.0)
        for (index, level) in envelope.enumerated() {
            if next < beats.count, index == beats[next].at { last = (Double(beats[next].at), beats[next].tempo); next += 1 }
            let rhythmic = Double(index) - last.at < rate * 1.05 ? min(1, last.tempo / 135) : 0
            rhythm += (rhythmic - rhythm) * (rhythmic > rhythm ? attack : release)
            var energy = max(0, min(1, (level / reference - 0.16) / 0.72))
            energy = energy * energy * (3 - 2 * energy)
            strength.append((Double(index) / rate, energy * (0.25 + 0.75 * rhythm)))
        }
        return (strength, beats.map { Double($0.at) / rate })
    }

    /// A local pulse, with accepted beats moved to what is audible.
    private static func beats(_ onsets: [Double], _ rate: Double, _ manual: Double?) -> [(at: Int, tempo: Double)] {
        var beats: [(at: Int, tempo: Double)] = []
        let block = pyRoundInt(rate * 4), context = pyRoundInt(rate * 2), tolerance = pyRoundInt(rate * 0.095)
        for start in stride(from: 0, to: onsets.count, by: block) {
            let end = min(start + block, onsets.count), origin = max(0, start - context)
            let local = Array(onsets[origin..<min(end + context, onsets.count)])
            let tempo, period, offset: Double
            if let manual {
                tempo = manual
                period = rate * 60 / tempo
                let pulse = (0..<Int((Double(local.count) / period).rounded(.up))).map { pyRoundInt(Double($0) * period) }
                var best = (phase: 0, energy: -Double.infinity)
                for phase in 0..<max(1, pyRoundInt(period)) {
                    let energy = pySum(pulse.lazy.filter { phase + $0 < local.count }.map { local[phase + $0] })
                    if energy > best.energy { best = (phase, energy) }
                }
                offset = Double(best.phase)
            } else {
                let found = Tempo.beat(local, rate, 60, 180)
                guard let bpm = found.bpm, bpm != 0, found.confidence >= 0.25 else { continue }
                tempo = bpm
                period = rate * 60 / tempo
                offset = found.phase * rate
            }
            let threshold = max(0.06, 0.32 * local.max()!)
            var matches: [Int] = [], expected = 0
            for beat in 0..<Int((Double(local.count) / period).rounded(.up)) {
                let centre = pyRoundInt(offset + Double(beat) * period)
                if centre >= local.count { break }
                expected += 1
                let lower = max(0, centre - tolerance), upper = min(local.count, centre + tolerance + 1)
                var peak = lower
                for i in lower..<upper where local[i] > local[peak] { peak = i }
                if local[peak] < threshold { continue }
                // The start of the transient rather than its loudest frame.
                var onset = peak
                while onset > max(lower, peak - 3), local[onset - 1] >= local[peak] * 0.5 { onset -= 1 }
                matches.append(origin + onset)
            }
            guard Double(matches.count) >= max(2, Double(expected) * 0.5) else { continue }
            for onset in matches where start <= onset && onset < end && (beats.last.map { Double(onset - $0.at) >= rate * 0.24 } ?? true) {
                beats.append((onset, tempo))
            }
        }
        return beats
    }
}
