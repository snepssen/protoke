import Foundation
import ProtokeDirector
import ProtokeNumerics

/// Artwork motion on the beat (`party_motion.Plan`). `MotionStage` gives it to the native renderers as curves,
/// and the Compatibility renderer gets maps.
struct PartyMotion {
    static let slip = 0.37, beatsPerMotion = 8, frameRate = 60.0
    var beats: [Double], vhs: Double?, order = Look.motions, vhsFallback: Double?, maxGap = 1.55

    init(beats: [Double], vhs: Double?, order: [String] = Look.motions, vhsFallback: Double? = nil, maxGap: Double = 1.55) {
        (self.beats, self.vhs, self.order, self.vhsFallback, self.maxGap) = (beats, vhs, order, vhsFallback, maxGap)
    }

    init(strength: [(Double, Double)], beats: [Double]) {
        func level(_ time: Double) -> Double {
            var low = 0, high = strength.count
            while low < high { let middle = (low + high) / 2; if time < strength[middle].0 { high = middle } else { low = middle + 1 } }
            return strength[max(0, low - 1)..<max(max(0, low - 1), min(strength.count, low + 2))].map(\.1).max() ?? 0
        }
        let active = beats.filter { level($0 + 0.09) > 0.16 }, last = strength.last?.0 ?? 0
        let slip = active.count < 5 ? nil : active[min(16, active.count / 2)...].first { $0 + Self.slip < last && level($0 + 0.09) > 0.42 }
        self.init(beats: active, vhs: slip, vhsFallback: active[(active.count / 2)...].first { $0 + Self.slip < last })
    }

    init?(_ value: PyValue?, numbers: (PyValue?) -> [Double]?) {
        guard let value, let beats = numbers(value["beats"]), let order = value["order"]?.listValue?.compactMap(\.string) else { return nil }
        self.init(beats: beats, vhs: value["vhs"]?.number, order: order, vhsFallback: value["vhsFallback"]?.number, maxGap: value["maxGap"]?.number ?? 1.55)
    }

    var value: PyValue {
        .dict(PyDict([("beats", .list(beats.map(PyValue.float))), ("vhs", vhs.map(PyValue.float) ?? .none), ("order", .list(order.map(PyValue.str))),
                      ("vhsFallback", vhsFallback.map(PyValue.float) ?? .none), ("maxGap", .float(maxGap))]))
    }
}

/// What the Compatibility renderer needs of a motion plan.
extension PartyMotion {
    private static let turn = 2 * Double.pi

    private static func smooth(_ value: Double) -> Double { let t = min(1, max(0, value)); return t * t * (3 - 2 * t) }

    /// The local beat length, kept through an unexpectedly long gap.
    private func beatLength(_ index: Int) -> Double {
        let history = beats[max(0, index - 4)...index]
        let recent = zip(history, history.dropFirst()).map { $1 - $0 }.filter { $0 >= 0.12 && $0 <= maxGap }.sorted()
        let middle = recent.count / 2
        let typical = recent.isEmpty ? nil : recent.count % 2 == 1 ? recent[middle] : (recent[middle - 1] + recent[middle]) / 2
        if index + 1 < beats.count {
            let gap = beats[index + 1] - beats[index]
            if gap >= 0.12, gap <= maxGap, typical.map({ gap <= $0 * 1.6 }) ?? true { return gap }
        }
        return typical ?? 0.5
    }

    /// The motion chosen in Look, in the song's own order when it is a mix.
    func select(_ effect: String, seed: UInt64, enabled: [String]?, speed: Double) -> PartyMotion {
        if effect == "vhs" { return PartyMotion(beats: beats, vhs: vhs ?? vhsFallback, order: []) }
        var chosen = beats
        if speed == 0.5 { chosen = stride(from: 0, to: beats.count, by: 2).map { beats[$0] } }
        if speed == 2 {
            let plain = PartyMotion(beats: beats, vhs: nil)
            chosen = beats.enumerated().flatMap { index, beat -> [Double] in
                guard index + 1 < beats.count, beats[index + 1] - beat <= plain.beatLength(index) * 1.05 else { return [beat] }
                return [beat, beat + (beats[index + 1] - beat) / 2]
            }
        }
        let gap = speed == 0.5 ? 3.10 : 1.55
        if Look.motions.contains(effect) { return PartyMotion(beats: chosen, vhs: nil, order: [effect], maxGap: gap) }
        var order = Look.motions.filter { enabled?.contains($0) ?? true }, random = PythonRandom(seed: seed)
        for i in stride(from: order.count - 1, to: 0, by: -1) { order.swapAt(i, random.randrange(i + 1)) }
        return PartyMotion(beats: chosen, vhs: enabled?.contains("vhs") ?? true ? vhs : nil, order: order, maxGap: gap)
    }

    /// The motions someone sees, for the statistics.
    func used(from start: Double, _ duration: Double) -> [String] {
        var found: [String] = []
        for (index, beat) in beats.enumerated() where !order.isEmpty {
            let middle = beat + beatLength(index) / 2, name = order[index / Self.beatsPerMotion % order.count]
            if start <= middle, middle < start + duration, !found.contains(name) { found.append(name) }
        }
        if let vhs, start <= vhs, vhs < start + duration { found.append("vhs") }
        return found
    }

    private func mix(_ time: Double) -> (previous: String, current: String, blend: Double, phase: Double, period: Double)? {
        var low = 0, high = beats.count
        while low < high { let middle = (low + high) / 2; if time < beats[middle] { high = middle } else { low = middle + 1 } }
        let index = low - 1
        guard index >= 0, !order.isEmpty else { return nil }
        // An untracked break can last seconds. The last bounce ends at the local tempo.
        let period = beatLength(index), phase = min(1, (time - beats[index]) / period)
        let scene = index / Self.beatsPerMotion, beat = index % Self.beatsPerMotion, current = order[scene % order.count]
        return (scene > 0 ? order[(scene - 1) % order.count] : current, current, Self.smooth((Double(beat) + phase) / 2), phase, period)
    }

    private static func weights(of name: String, _ phase: Double, _ beat: Double, _ time: Double) -> [(String, Double)] {
        let wave = phase < 1 ? sin(Double.pi * phase) : 0, pulse = power(wave, 2), swing = sin(turn * phase)
        switch name {
        case "bounce": return [("bounce", power(pulse, 0.65) * max(0.78, min(1.22, beat / 0.5)))]
        case "pulse", "bloom", "crest": return [(name, pulse)]
        case "roll": return [("roll", swing * pulse)]
        case "wave": return [("wave_sin", cos(turn * time * 0.9) * pulse), ("wave_cos", -sin(turn * time * 0.9) * pulse)]
        default: return [("stretch", swing * pulse)]
        }
    }

    private func weights(_ time: Double, _ scale: Double) -> [(String, Double)] {
        guard let state = mix(time) else { return [] }
        var found: [(String, Double)] = []
        for (motion, amount) in [(state.previous, 1 - state.blend), (state.current, state.blend)] where amount > 0 {
            for (key, value) in Self.weights(of: motion, state.phase, state.period, time) {
                if let known = found.firstIndex(where: { $0.0 == key }) { found[known].1 += amount * value * scale } else { found.append((key, 0 + amount * value * scale)) }
            }
        }
        return found.filter { abs($0.1) > 1e-5 }
    }

    /// Falls off broadly across the picture: no edge is still, and nothing in the middle is.
    private static func fields(_ x: Double, _ y: Double, _ short: Double) -> [(String, Double, Double)] {
        let radius = hypot(x, y) / 2.0.squareRoot(), centre = 1 - 0.50 * smooth(radius), rim = 0.52 + 0.48 * smooth(radius)
        let phase = x * 2.8 + y * 1.9, waveX = 0.009 * short * rim, waveY = 0.021 * short * rim
        return [("bounce", 0, 0.024 * short * rim), ("pulse", -x * 0.026 * short * centre, (0.005 - y * 0.025) * short * centre),
                ("bloom", (0.006 - x * 0.015) * short * centre, (0.014 - y * 0.029) * short * centre),
                ("roll", -y * 0.032 * short * rim, x * 0.028 * short * rim),
                ("wave_sin", sin(phase) * waveX, sin(phase) * waveY), ("wave_cos", cos(phase) * waveX, cos(phase) * waveY),
                ("stretch", x * (0.75 + 0.25 * y) * 0.037 * short * rim, -y * (0.75 - 0.25 * x) * 0.025 * short * rim)]
    }

    /// A coarse displacement map for each frame, which FFmpeg enlarges and applies.
    struct Map {
        let path: String, columns: Int, rows: Int, step: Int, padding: Int
        var size: String { "\(columns)x\(2 * rows)" }

        func filters(_ width: Int, _ height: Int) -> [String] {
            let crop = "crop=\(width):\(height):\(step):\(step)", scale = "scale=\(columns * step):\(rows * step):flags=bilinear", pad = padding
            return ["[motion]format=gbrp,pad=\(width + 2 * pad):\(height + 2 * pad):\(pad):\(pad),fillborders=left=\(pad):right=\(pad):top=\(pad):bottom=\(pad):mode=mirror[overscan]",
                    "[2:v]split[mesh_x][mesh_y]",
                    "[mesh_x]crop=\(columns):\(rows):0:0,\(scale),\(crop)[xmap]",
                    "[mesh_y]crop=\(columns):\(rows):0:\(rows),\(scale),\(crop)[ymap]",
                    "[overscan][xmap][ymap]remap[warped]"]
        }
    }

    /// Writes the maps: both axes one above the other, 16 bits each, a frame after another.
    func writeMap(_ path: String, _ width: Int, _ height: Int, duration: Double, origin: Double, extreme: Bool, strength: Double, check: () throws -> Void) throws -> Map {
        let short = Double(min(width, height)), step = max(12, 2 * pyRoundInt(short / 72))
        let columns = Int((Double(width) / Double(step)).rounded(.up)) + 2, rows = Int((Double(height) / Double(step)).rounded(.up)) + 2
        let padding = step * (2 + Int((short * 0.10 / Double(step)).rounded(.up))), count = columns * rows
        func places(_ n: Int) -> [Int] { (0..<n).map { $0 * step - step + step / 2 - 1 } }
        let xs = places(columns), ys = places(rows)
        let nx = xs.map { 2 * Double($0) / Double(width - 1) - 1 }, ny = ys.map { 2 * Double($0) / Double(height - 1) - 1 }
        var base = [Float](repeating: 0, count: 2 * count), fields: [String: [Float]] = [:]
        var radius = [Float](repeating: 0, count: count), crest = base
        for row in 0..<rows {
            for column in 0..<columns {
                let i = row * columns + column, x = nx[column], y = ny[row]
                base[i] = Float(xs[column] + padding)
                base[count + i] = Float(ys[row] + padding)
                for (name, dx, dy) in Self.fields(x, y, short) {
                    fields[name, default: [Float](repeating: 0, count: 2 * count)][i] = Float(dx)
                    fields[name]![count + i] = Float(dy)
                }
                radius[i] = Float(hypot(x, y) / 2.0.squareRoot())
                crest[i] = Float((-0.034 * x + 0.007) * short)
                crest[count + i] = Float((-0.028 * y + 0.006) * short)
            }
        }
        let edges = nx.map { Float(0.12 + 0.88 * power(min(1, abs($0)), 1.55)) }, intensity = strength * (extreme ? 1.22 : 1)
        func packed(_ values: [Float]) -> Data {
            values.map { UInt16($0.rounded(.toNearestOrEven)).littleEndian }.withUnsafeBytes { Data($0) }
        }
        let identity = packed(base)
        guard FileManager.default.createFile(atPath: path, contents: nil), let file = FileHandle(forWritingAtPath: path) else {
            throw PreparedState.Unsupported("The motion of the artwork could not be written.")
        }
        defer { try? file.close() }
        for frame in 0..<max(1, Int((duration * Self.frameRate).rounded(.up))) {
            if frame % 12 == 0 { try check() }
            let time = origin + Double(frame) / Self.frameRate
            var weights = weights(time, intensity), coordinates = base
            let amount = weights.firstIndex { $0.0 == "crest" }.map { weights.remove(at: $0).1 } ?? 0, slip = slip(time, ny, short, intensity)
            if weights.isEmpty, slip.isEmpty, amount == 0 { try file.write(contentsOf: identity); continue }
            for (name, weight) in weights {
                let field = fields[name]!, weight = Float(weight)
                for i in coordinates.indices { coordinates[i] += field[i] * weight }
            }
            if amount != 0 {
                let front = Float(mix(time)!.phase * 1.12), amount = Float(amount)
                for i in 0..<count {
                    let distance = (radius[i] - front) / 0.32, envelope = 0.30 + 0.70 * exp(-(distance * distance))
                    coordinates[i] += crest[i] * envelope * amount
                    coordinates[count + i] += crest[count + i] * envelope * amount
                }
            }
            for (row, shift) in slip.enumerated() { for column in 0..<columns { coordinates[row * columns + column] += Float(shift) * edges[column] } }
            try file.write(contentsOf: packed(coordinates))
        }
        return Map(path: path, columns: columns, rows: rows, step: step, padding: padding)
    }

    /// The same as curves, 60 a second, for the native renderers: how much of each movement there is, and where a slip runs.
    func curves(_ count: Int, origin: Double, intensity: Double) -> [String: [Double]] {
        let names = ["bounce": "bounce", "pulse": "pulse", "bloom": "bloom", "roll": "roll", "wave_sin": "waveSin", "wave_cos": "waveCos", "stretch": "stretch", "crest": "crest"]
        var found = Dictionary(uniqueKeysWithValues: (names.values + ["front", "slip", "slipAt"]).map { ($0, [Double](repeating: 0, count: count)) })
        for frame in 0..<count {
            let time = origin + Double(frame) / Self.frameRate
            for (name, value) in weights(time, intensity) { found[names[name]!]![frame] = value }
            if found["crest"]![frame] != 0 { found["front"]![frame] = mix(time)!.phase * 1.12 }
            if let (burst, centre) = burst(time) { found["slip"]![frame] = burst * intensity; found["slipAt"]![frame] = centre }
        }
        return found
    }

    /// How strong a tape slip is at a time, and the row it has reached.
    private func burst(_ time: Double) -> (strength: Double, centre: Double)? {
        let elapsed = vhs.map { time - $0 } ?? -1
        guard elapsed >= 0, elapsed < Self.slip else { return nil }
        let strength = Self.smooth(elapsed / 0.055) * (1 - Self.smooth((elapsed - 0.30) / 0.055))
        return strength == 0 ? nil : (strength, -0.64 + 1.25 * (elapsed / Self.slip))
    }

    /// The rows a tape slip moves: a soft catch, a short slip and a quicker return.
    private func slip(_ time: Double, _ ys: [Double], _ short: Double, _ intensity: Double) -> [Double] {
        guard let (burst, centre) = burst(time) else { return [] }
        return ys.map { (exp(-power(($0 - centre) / 0.105, 2)) - 0.68 * exp(-power(($0 - centre + 0.28) / 0.075, 2))) * 0.066 * short * burst * intensity }
    }
}
