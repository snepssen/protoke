import Foundation
import ProtokeDirector
import ProtokeNumerics

/// The song's measured beat and spectrum, as preparation left them (`audio_visuals.Analysis`).
struct MusicAnalysis {
    let duration: Double, bands: [[Double]], strength: [(time: Double, level: Double)], beats: [Double], beatOffset: Int, vocals: [Int]?
    let motion: PartyMotion?, origin: Double

    init(duration: Double, bands: [[Double]], strength: [(time: Double, level: Double)], beats: [Double], beatOffset: Int, vocals: [Int]?, motion: PartyMotion?, origin: Double) {
        (self.duration, self.bands, self.strength, self.beats) = (duration, bands, strength, beats)
        (self.beatOffset, self.vocals, self.motion, self.origin) = (beatOffset, vocals, motion, origin)
    }

    init?(_ value: PyValue?, _ song: PreparedState) {
        guard let value, let duration = value["duration"]?.number else { return nil }
        self.duration = duration
        bands = song.table(value["bands"])
        strength = song.table(value["strength"]).map { ($0[0], $0[1]) }
        beats = song.numbers(value["beats"]) ?? []
        beatOffset = value["beatOffset"]?.integer ?? 0
        vocals = value["vocals"].flatMap { $0.isNone ? nil : song.numbers($0)?.map(Int.init) }
        motion = PartyMotion(value["motion"], numbers: song.numbers)
        origin = value["origin"]?.number ?? 0
    }
}

extension PreparedState {
    /// Rows of a table, wherever it is kept.
    func table(_ value: PyValue?) -> [[Double]] {
        guard let value else { return [] }
        if let rows = value.listValue { return rows.map { $0.listValue?.compactMap(\.number) ?? [] } }
        guard let shape = value["shape"]?.listValue?.compactMap(\.integer), shape.count == 2, let flat = numbers(value) else { return [] }
        return (0..<shape[0]).map { Array(flat[$0 * shape[1]..<($0 + 1) * shape[1]]) }
    }
}

/// The vector equaliser (`audio_visuals.write_equaliser`).
enum Equaliser {
    static let frequencies = [70, 86, 108, 140, 171, 210, 264, 327, 404, 505, 622, 769, 956, 1188, 1476, 1826, 2261, 2804, 3480, 4318, 5360, 6649]
    static let fps = 20.0

    private static func path(_ points: [(Double, Double)]) -> String {
        let text = points.map { "\(pyRoundInt($0.0)) \(pyRoundInt($0.1))" }
        return "m \(text[0]) l " + text.dropFirst().joined(separator: " ")
    }
    private static func rectangle(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> String { path([(x, y), (x + w, y), (x + w, y + h), (x, y + h)]) }

    private static func perimeter(_ position: Double, _ width: Double, _ height: Double, _ inset: Double) -> (Double, Double) {
        let part = position - position.rounded(.down), fraction = part * 4
        let (x0, y0, x1, y1) = (inset, inset, width - inset, height - inset)
        if fraction < 1 { return (x0 + (x1 - x0) * fraction, y0) }
        if fraction < 2 { return (x1, y0 + (y1 - y0) * (fraction - 1)) }
        if fraction < 3 { return (x1 - (x1 - x0) * (fraction - 2), y1) }
        return (x0, y1 - (y1 - y0) * (fraction - 3))
    }

    private static func strand(_ time: Double, _ width: Double, _ height: Double, _ energy: Double, _ phase: Double, _ thickness: Double) -> String {
        var outer: [(Double, Double)] = [], inner: [(Double, Double)] = []
        for i in 0..<13 {
            let offset = time * 0.19 + phase - Double(i) * 0.009
            let inset = pyMin(width, height) * (0.044 + 0.014 * sin(Double(i) * 0.56 + time * 3))
            outer.append(perimeter(offset, width, height, inset))
            inner.append(perimeter(offset, width, height, inset + thickness * energy))
        }
        return path(outer + inner.reversed())
    }

    /// The local beat length, through an unexpectedly long gap (`party_motion.beat_length`).
    static func beatLength(_ beats: [Double], _ index: Int) -> Double {
        let history = beats[max(0, index - 4)...index]
        let recent = zip(history, history.dropFirst()).map { $1 - $0 }.filter { 0.12 <= $0 && $0 <= 1.55 }
        let typical = recent.isEmpty ? nil : median(recent)
        if index + 1 < beats.count {
            let gap = beats[index + 1] - beats[index]
            if 0.12 <= gap, gap <= 1.55, typical.map({ gap <= $0 * 1.6 }) ?? true { return gap }
        }
        return typical.flatMap { $0 == 0 ? nil : $0 } ?? 0.5
    }

    static func document(_ analysis: MusicAnalysis, _ format: VideoFormat, _ settings: PyDict, _ palette: [String], _ words: [PyDict]) -> String {
        let width = Double(format.width), height = Double(format.height), short = pyMin(width, height), layout = settings.text("waveform")
        let party = settings.text("visualMode") == "party", extreme = party && settings.flag("extremeMode"), controls = settings["motionControls"]?.dictValue
        let lights = party && (controls?.flag("lights") ?? true)
        let lightSpeed = controls?.number("lightsSpeed", 1) ?? 1, lightStrength = controls?.number("lightsStrength", 1) ?? 1
        let colours = palette.map(LyricSubtitles.colour), perimeter = [colours[0], colours[1], colours[3]]
        let windows = PreparedState.windows(words).map { ($0.listValue![0].number!, $0.listValue![1].number!) }
        func clearance(_ time: Double) -> Double {
            let index = windows.firstIndex { $0.0 > time } ?? windows.count
            if index > 0, time < windows[index - 1].1 { return 0 }
            return index < windows.count ? pyMin(1, (windows[index].0 - time) / 0.18) : 1
        }
        var out = LyricSubtitles.header
        for (key, value) in [("WIDTH", "\(format.width)"), ("HEIGHT", "\(format.height)"), ("FONT", "Arial"), ("ASIZE", "18"), ("ISIZE", "18"),
                             ("ACTIVE", colours[0]), ("INACTIVE", colours[0]), ("AOUT", "0"), ("IOUT", "0")] {
            out = out.replacingOccurrences(of: "%\(key)%", with: value)
        }
        var beatIndex = 0, lastBeat = -10.0
        for (index, levels) in analysis.bands.enumerated() {
            let time = Double(index) / fps, end = pyMin(Double(index + 1) / fps, analysis.duration)
            if end - time < 0.01 { break }
            var groups = [[String]](repeating: [], count: colours.count)
            let count = levels.count, last = Double(max(1, count - 1))
            let span = (layout == "side" ? height * 0.76 : width * (layout == "center" ? 0.43 : 0.86)) / Double(count)
            let energy = analysis.strength.isEmpty ? 0 : analysis.strength[min(index * 4, analysis.strength.count - 1)].level
            while beatIndex < analysis.beats.count, analysis.beats[beatIndex] <= time { lastBeat = analysis.beats[beatIndex]; beatIndex += 1 }
            var front = 0.0, pulse = 0.0
            if beatIndex > 0, layout == "center" {
                let beat = analysis.beats[beatIndex - 1], progress = (time - beat) / beatLength(analysis.beats, beatIndex - 1)
                if progress < 1, clearance(beat) != 0 {
                    let clear = clearance(time)
                    (front, pulse) = (progress, pyMin(1, energy * 1.6) * clear * (1 - 0.52 * progress))
                }
            }
            let vocal = analysis.vocals.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            for (band, level) in levels.enumerated() {
                let distance = (Double(band) / last - front) / 0.13
                let display = pyMin(100, level + 40 * pulse * exp(-(distance * distance)))
                if display < 2 { continue }
                let length = display / 100 * short * 0.105, place = Double(band)
                var shapes: [String]
                if layout == "side" { shapes = [rectangle(width * 0.955 - length, height * 0.90 - place * span, length, span * 0.58)] }
                else if layout == "center" {
                    let x = (place + 0.45) * span, bar = span * 0.56
                    shapes = [rectangle(width / 2 + x, height * 0.935 - length, bar, length), rectangle(width / 2 - x - bar, height * 0.935 - length, bar, length)]
                } else { shapes = [rectangle(width * 0.07 + place * span, height * 0.935 - length, span * 0.56, length)] }
                let role: Int
                if level >= 94 { role = 0 } else if level < 23 { role = 4 } else if frequencies[band] < 225 { role = 1 }
                else if let vocal { role = vocal & (1 << band) != 0 ? 2 : 3 } else { role = (350...2800).contains(frequencies[band]) ? 2 : 3 }
                groups[role].append(contentsOf: shapes)
            }
            let stamp = "\(LyricSubtitles.time(time)),\(LyricSubtitles.time(end))"
            func event(_ layer: Int, _ colour: String, _ opacity: Double, _ drawing: String) {
                if drawing.isEmpty { return }
                out += "Dialogue: \(layer),\(stamp),Active,,0,0,0,{\\an7\\pos(0,0)\\bord0\\shad0\\1c\(colour)\\1a&H\(hex(pyRoundInt(255 * (1 - opacity))))&\\p1}\(drawing)\n"
            }
            for role in groups.indices { event(1, colours[role], role == 0 ? 0.97 : role == 4 ? 0.52 : 0.83, groups[role].joined(separator: " ")) }
            if lights, energy * lightStrength > 0.025 {
                for number in 0..<(extreme ? 3 : 2) {
                    event(0, perimeter[(index / 10 + number) % 3], energy * lightStrength * (extreme ? 0.72 : 0.57),
                          strand(time * lightSpeed, width, height, energy, Double(number) / 3, short * 0.027))
                }
                let age = (time - lastBeat) * lightSpeed
                if 0 <= age, age < 0.4 {
                    let inset = short * (0.025 + age * 0.17), line = short * 0.004
                    event(0, perimeter[beatIndex % 3], energy * lightStrength * (1 - age / 0.4) * 0.69, [
                        rectangle(inset, inset, width - 2 * inset, line), rectangle(inset, height - inset, width - 2 * inset, line),
                        rectangle(inset, inset, line, height - 2 * inset), rectangle(width - inset, inset, line, height - 2 * inset),
                    ].joined(separator: " "))
                }
            }
        }
        return out
    }

    static func hex(_ value: Int) -> String {
        let text = String(abs(value), radix: 16, uppercase: true)
        return (value < 0 ? "-" : "") + (text.count < 2 && value >= 0 ? "0" : "") + text
    }

    /// The earlier Party light and colour, as curves (`render_composition.legacy_lighting`).
    static func lighting(_ analysis: MusicAnalysis, _ controls: PyDict) -> (light: [PyValue], hue: [PyValue]) {
        let strength = analysis.strength, beats = analysis.beats, offset = analysis.beatOffset
        guard !strength.isEmpty else { return ([], []) }
        let rate = 60.0, last = strength.count - 1, sampleRate = last > 0 ? 1 / strength[1].time : rate
        func rounded(_ value: Double, _ digits: Int = 3) -> Double { Double(String(format: "%.\(digits)f", value))! }
        var lights: [Int: Double] = [:], hues: [Int: [Double]] = [:]
        var beat = -1, previous: Double?
        if controls.flag("lights") {
            for frame in stride(from: 0, to: max(1, Int((strength[last].time * rate).rounded(.up))), by: 2) {
                let opacity = pyRound(strength[min(last, pyRoundInt(Double(frame) * sampleRate / rate))].level, 3), time = Double(frame) / rate
                while beat + 1 < beats.count, beats[beat + 1] <= time { beat += 1 }
                var phase = time * 2
                if beat >= 0 {
                    let gap = beat + 1 < beats.count ? beats[beat + 1] - beats[beat] : 0.5
                    phase = Double(offset + beat) + (time - beats[beat]) / pyMax(0.24, gap)
                }
                let pulse = 0.38 + 0.62 * (1 + cos(2 * Double.pi * phase * controls.number("lightsSpeed", 1))) / 2
                let light = pyRound(opacity * pulse * controls.number("lightsStrength", 1), 3)
                if light != previous { lights[frame] = light; previous = light }
            }
        }
        if controls.flag("hue") {
            let step = 57 * controls.number("hueSpeed", 1)
            func angle(_ number: Int) -> Double { rounded((Double(number) * step).truncatingRemainder(dividingBy: 360)) }
            if offset != 0 { hues[0, default: []].append(angle(offset)) }
            for (number, time) in beats.enumerated() { hues[Int((time * rate).rounded(.up)), default: []].append(angle(number + offset + 1)) }
        }
        var light: [(Int, PyValue)] = [], hue: [(Int, PyValue)] = []
        func append(_ points: inout [(Int, PyValue)], _ time: Int, _ value: PyValue) {
            if let end = points.last, time == end.0 { points[points.count - 1].1 = value } else if points.last.map({ time > $0.0 }) ?? true { points.append((time, value)) }
        }
        for frame in Set(lights.keys).union(hues.keys).sorted() {
            let time = pyRoundInt(rounded(pyMax(0, Double(frame) / rate - 0.000001), 6) * 1e6)
            if let value = lights[frame] { append(&light, time, .float(rounded(value) * 0.18)) }
            for value in hues[frame] ?? [] {
                append(&hue, max(0, time - 1), hue.last?.1 ?? 0)
                append(&hue, time, .float(value * (Double.pi / 180) * controls.number("hueStrength", 1)))
            }
        }
        func rows(_ points: [(Int, PyValue)]) -> [PyValue] { points.map { .dict(PyDict([("time", .int($0.0)), ("value", $0.1)])) } }
        return (rows(light), rows(hue))
    }
}
