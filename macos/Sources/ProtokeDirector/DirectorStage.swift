import Foundation
import ProtokeNumerics

/// The staging of "e54" plans: a camera on an endless path, a push on the beat, and stage light,
/// all on the song's own beats and gated by how much is going on in each scene.
///
/// Its numbers are written into the plan, so a saved song keeps its staging when these tables change.
/// Everything is made of transforms, light and images both renderers already draw.
extension Director {
    /// At full musical energy and high intensity. Distances are fractions of the picture's width, angles are radians.
    struct Stage {
        /// Reach of the endless path, and how many beats one round takes.
        let sway: Double, loop: Int
        /// The push on a beat, and every how many beats.
        let punch: Double, every: Int
        /// The slow approach within energetic scenes, and the camera's lean.
        let zoom, twist: Double
        /// Opacity of the soft lights and of the beams, brightness on a beat in stops, movement of the hue.
        let wash, beams, flash, hue: Double
        let sparks, face: Double
    }

    static let stages: [String: Stage] = [
        "precision": Stage(sway: 0, loop: 64, punch: 0, every: 4, zoom: 0, twist: 0, wash: 0.10, beams: 0, flash: 0.03, hue: 0, sparks: 0, face: 0.6),
        "gentle": Stage(sway: 0.014, loop: 32, punch: 0, every: 4, zoom: 0.025, twist: 0.004, wash: 0.22, beams: 0, flash: 0.05, hue: 0.12, sparks: 0.45, face: 0.8),
        "cinematic": Stage(sway: 0.020, loop: 16, punch: 0.012, every: 4, zoom: 0.075, twist: 0.009, wash: 0.32, beams: 0.12, flash: 0.14, hue: 0.10, sparks: 0.6, face: 0.95),
        "electronic": Stage(sway: 0.026, loop: 8, punch: 0.034, every: 1, zoom: 0.06, twist: 0.013, wash: 0.42, beams: 0.30, flash: 0.36, hue: 0.45, sparks: 1.0, face: 1.1),
        "party": Stage(sway: 0.040, loop: 8, punch: 0.058, every: 1, zoom: 0.085, twist: 0.028, wash: 0.52, beams: 0.44, flash: 0.52, hue: 0.60, sparks: 1.5, face: 1.3),
    ]
    static let strengths: [String: Double] = ["low": 0.5, "moderate": 0.8, "high": 1.0, "maximum": 1.2]
    static let roleDrive: [String: Double] = ["intro": 0.36, "quiet": 0.30, "breakdown": 0.30, "outro": 0.34, "flow": 0.66, "instrumental": 0.74, "build": 0.80,
                                              "peak": 0.95, "drop": 1.0]

    /// Adds the staging to a plan: `stage` for the song and `drive` for each scene.
    static func addStage(to plan: inout PyDict, _ sections: [PyValue], _ c: Controls) throws {
        guard let stage = stages[c.profile] ?? stages["cinematic"], let strength = strengths[c.intensity], var scenes = plan["scenes"]?.listValue?.map({ $0.dictValue! }) else { return }
        let move = c.reducedMotion ? 0 : strength
        func number(_ value: Double) -> PyValue { .float(pyRound(value, 4)) }
        plan["version"] = 3
        plan["stage"] = .dict(PyDict([
            ("sway", number(stage.sway * move)), ("loop", .int(stage.loop)), ("punch", number(stage.punch * move)), ("every", .int(stage.every)),
            ("zoom", number(stage.zoom * move)), ("twist", number(stage.twist * move)), ("wash", number(min(0.62, stage.wash * strength))), ("beams", number(min(0.55, stage.beams * strength))),
            ("flash", number(min(0.6, stage.flash * strength) * (c.reducedFlashing ? 0.35 : 1))), ("hue", number(stage.hue * strength)), ("sparks", number(stage.sparks * move)),
            ("glow", number(min(1.2, stage.flash * strength * 1.8))),
        ]))
        // Sections of one song are compared with each other, so that a loud song has calm passages too.
        let energies = sections.map { $0.get("energy", .float(0.5)).number ?? 0.5 }, low = energies.min() ?? 0, spread = (energies.max() ?? 0) - low
        for i in scenes.indices {
            let place = spread > 0.08 ? (energies[i] - low) / spread : 0.6
            let drive = min(1, (roleDrive[scenes[i]["role"]?.string ?? "flow"] ?? 0.66) * (0.72 + 0.46 * place))
            scenes[i]["drive"] = number(drive)
            if var character = scenes[i]["character"]?.dictValue {
                character["movement"] = number(min(1.35, stage.face * (0.42 + 0.68 * drive) * (0.55 + 0.45 * strength)))
                scenes[i]["character"] = .dict(character)
            }
        }
        plan["scenes"] = .list(scenes.map(PyValue.dict))
    }
}

extension DirectorCompiler {
    struct Staging {
        let settings: PyDict, scenes: [Scene], drives: [Double], channels: [String: [Double]], duration: Double
        /// The most light changes in a second, and the largest in stops.
        let frequency, exposure: Double
        let width, height: Int
        /// Where the artwork is.
        let rect: [Double], framed: Bool, treatment, composition: String, level: Int
        let reducedMotion: Bool, seed: Int
        let palettes: [[[Double]]]
        let plate, overlay, subject: PyValue?, text: [PyValue], isSearched: Bool, points: [PyValue]
        let hasFace: Bool, visor: [Double], fall: Double?
    }

    /// Beats where the analysis put them, continued at the song's tempo where there are none.
    static func beats(_ structure: PyDict, _ tempo: Double, _ duration: Double) -> [(time: Double, down: Bool)] {
        var found: [(time: Double, down: Bool)] = []
        for event in structure["events"]?.listValue ?? [] {
            guard let time = event["time"]?.number, let kind = event["kind"]?.string, ["beat", "downbeat"].contains(kind) else { continue }
            if let last = found.last, time - last.time < 0.02 { found[found.count - 1].down = last.down || kind == "downbeat" } else if time > found.last?.time ?? -1 { found.append((time, kind == "downbeat")) }
        }
        let length = 60 / min(240, max(40, tempo))
        var filled: [(time: Double, down: Bool)] = []
        func fill(until end: Double) {
            while let last = filled.last, end - last.time > length * 1.6 { filled.append((last.time + length, filled.count % 4 == 0)) }
        }
        if let first = found.first, first.time > length { filled.append((first.time.truncatingRemainder(dividingBy: length), true)) } else if found.isEmpty { filled.append((0, true)) }
        for beat in found { fill(until: beat.time); if beat.time > filled.last?.time ?? -1 { filled.append(beat) } }
        fill(until: duration + 2 * length)
        return filled
    }

    /// The same hue at a given strength. Pastels would only turn grey in the dark.
    static func deep(_ colour: [Double], _ strength: Double, _ grey: Double = 0.8) -> [Double] {
        let least = (colour.min() ?? 0) * grey, most = (colour.max() ?? 0) - least
        return colour.map { most > 0 ? pyRound(($0 - least) / most * strength, 4) : strength }
    }

    /// White lyrics have to stand out from a pale palette.
    static func readable(_ colour: [Double]) -> [Double] {
        let light = 0.3 * colour[0] + 0.59 * colour[1] + 0.11 * colour[2]
        return light > 0.46 ? deep(colour, (colour.max() ?? 1) * 0.46 / light, 0.35) : colour
    }

    mutating func drawStage(_ s: Staging) throws {
        func setting(_ key: String) -> Double { s.settings[key]?.number ?? 0 }
        let w = Double(s.width), h = Double(s.height), grid = times.count > 1 ? times[1] - times[0] : 0.05, count = times.count
        let beats = Self.beats(r.structure, r.plan["tempo"]?.number ?? 120, s.duration)
        func smooth(_ values: [Double], _ seconds: Double) -> [Double] { Self.average(values, reach: max(1, pyRoundInt(seconds / grid))) }
        func at(_ values: [Double], _ time: Double) -> Double {
            guard count > 1 else { return values.first ?? 0 }
            let place = min(Double(count - 1), max(0, time / grid)), i = min(count - 2, Int(place))
            return values[i] + (values[i + 1] - values[i]) * (place - Double(i))
        }

        // How much is going on: the scene's part in the song, a build that rises, and the level of the music itself.
        var drive = [Double](repeating: 0.4, count: count)
        for (scene, value) in zip(s.scenes, s.drives) {
            let rises = scene.camera == "creep"
            for i in 0..<count where times[i] >= scene.start && times[i] < scene.end {
                drive[i] = value * (rises ? 0.5 + 0.5 * (times[i] - scene.start) / max(0.1, scene.end - scene.start) : 1)
            }
        }
        let energy = s.channels["energy"]!, bass = s.channels["bass"] ?? energy, drums = s.channels["drums"] ?? energy, level = smooth(energy, 0.8)
        drive = zip(smooth(drive, 0.35), level).map { (part: Double, loud: Double) -> Double in part * (0.55 + 0.45 * min(1, loud * 1.25)) }

        // MARK: Camera
        let sway = setting("sway"), punch = setting("punch"), zoom = setting("zoom"), twist = setting("twist"), loop = max(1, setting("loop")), every = max(1, Int(setting("every")))
        let isMoving = sway > 0 || punch > 0 || zoom > 0, step = 1.0 / 30
        // The place on the path runs with the beats, evened out so that an uneven beat is no jerk.
        var steady = [Double](repeating: 0, count: count), beat = 0
        for i in 0..<count {
            while beat + 2 < beats.count, beats[beat + 1].time <= times[i] { beat += 1 }
            guard beats.count > 1 else { steady[i] = times[i] * 2; continue }
            steady[i] = Double(beat) + (times[i] - beats[beat].time) / (beats[beat + 1].time - beats[beat].time)
        }
        steady = smooth(steady, 0.6)
        let start = Double(((s.seed % 628) + 628) % 628) / 100
        /// Each beat's push: as strong as its drums, and strongest on the first of a bar.
        let hits = beats.enumerated().compactMap { index, beat -> (Double, Double)? in
            guard every == 1 || beat.down else { return nil }
            let low: Double = 0.8 * at(bass, beat.time + 0.05)
            let strength: Double = max(at(drums, beat.time), at(drums, beat.time + 0.08), low)
            guard strength > 0.12 else { return nil }
            let accent: Double = beat.down || every > 1 ? 1 : 0.68
            return (beat.time, (0.35 + 0.65 * strength) * accent * at(drive, beat.time))
        }
        var moments: [Double] = [], x: [Double] = [], y: [Double] = [], lean: [Double] = [], cover: [Double] = [], near: [Double] = [], hit = 0
        let aspect = max(w, h) / min(w, h)
        if isMoving {
            var time = 0.0
            while time <= s.duration + step { moments.append(time); time += step }
            // The push starts on the beat, not on the nearest sample.
            let edges: [Double] = hits.flatMap { (hit: (Double, Double)) -> [Double] in [hit.0 - 0.012, hit.0 + 0.035] }.filter { $0 > 0 && $0 < s.duration }
            moments = Set(moments + edges).sorted()
            for time in moments {
                let phase = 2 * .pi * at(steady, time) / loop + start, much = at(drive, time)
                x.append(sway * much * sin(phase)); y.append(sway * 0.62 * much * sin(2 * phase)); lean.append(twist * much * sin(phase + 0.7))
                // The furthest the path goes at this energy: the picture never shows its edge, and does not zoom with every bend.
                cover.append(aspect * sin(twist * much) + 2 * sway * much + 0.004)
                while hit < hits.count, hits[hit].0 - 0.012 <= time { hit += 1 }
                var push = 0.0
                for (from, strength) in hits[max(0, hit - 3)..<hit] {
                    let since = time - from
                    let shape: Double = since < 0.035 ? max(0, since + 0.012) / 0.047 : exp(-(since - 0.035) / 0.17)
                    push = max(push, strength * shape)
                }
                near.append(punch * push + zoom * much)
            }
        }
        func track(_ name: String, _ at: [Double], _ values: [Double], _ tolerance: Double) -> PyValue {
            out.signals.append(.dict(PyDict([("id", .str(name)), ("stem", "master"), ("feature", .str(name)), ("values", Self.simplify(at, values, tolerance))])))
            return .str(name)
        }
        if isMoving {
            for (name, values, tolerance) in [("stage.x", x, 0.0002), ("stage.y", y, 0.0002), ("stage.lean", lean, 0.0002), ("stage.cover", cover, 0.0004), ("stage.near", near, 0.0006)] {
                _ = track(name, moments, values, tolerance)
            }
        }
        /// The camera seen from a layer: what is nearer moves more.
        func camera(_ amount: Double, covers: Bool = true) -> [PyValue] {
            guard isMoving, amount > 0 else { return [] }
            let part = PyValue.float(pyRound(amount, 4))
            return [Self.route("stage.x", "x", part), Self.route("stage.y", "y", part), Self.route("stage.lean", "rotation", part), Self.route("stage.near", "scale", part)]
                + (covers ? [Self.route("stage.cover", "scale", part)] : [])
        }

        // MARK: Light
        // Brightness changes on beats, no more often than is safe. Everything else follows the music slowly.
        let pulse = Self.boundedPulse(s.channels[every == 1 ? "beatPulse" : "downbeatPulse"] ?? energy, grid, s.frequency, 0.18)
        let flash: [Double] = pulse.indices.map { (i: Int) -> Double in pulse[i] * drive[i] * (0.45 + 0.55 * max(drums[i], 0.3)) }
        let slow = s.frequency < 2 ? 0.4 : 0.16, open = drive.map { 0.3 + 0.7 * $0 }
        _ = track("stage.flash", times, flash, 0.02)
        let hue = zip(steady, drive).map { (beat: Double, part: Double) -> Double in
            let angle: Double = 2 * Double.pi * beat / 48 + start
            return sin(angle) * (0.35 + 0.65 * part)
        }
        _ = track("stage.hue", times, hue, 0.02)
        let brightness = min(s.exposure >= 0.12 ? 0.6 : s.exposure, setting("flash")), tint = setting("hue")
        let light: [PyValue] = [Self.route("stage.flash", "exposure", .float(pyRound(brightness, 4)))]
        func colours(_ list: [[Double]]) -> PyValue { .list(list.map { .list($0.map { .float($0) }) }) }
        let size: [PyValue] = [.int(s.width), .int(s.height)]
        let isStill = s.framed && s.treatment == "static"

        // The picture moves as one piece, its lettering with it: nothing is bent, and no lettering leaves the frame.
        var own: [PyValue] = [], isPoster = false
        if s.framed, s.plate != nil, s.treatment == "depth", isMoving {
            var reach = s.isSearched ? 0.0 : 0.5
            for polygon in s.text {
                for point in polygon.listValue ?? [] {
                    guard let u = point.listValue?.first?.number, let v = point.listValue?.last?.number else { continue }
                    reach = max(reach, abs(s.rect[0] + u * s.rect[2] - 0.5), abs(s.rect[1] + v * s.rect[3] - 0.5))
                }
            }
            let most: Double = zip(cover, near).map { (a: Double, b: Double) -> Double in a + b }.max() ?? 0
            let travel: Double = zip(x, y).map { (a: Double, b: Double) -> Double in max(abs(a), abs(b)) }.max() ?? 0
            let tilt: Double = lean.map { abs($0) }.max() ?? 0
            let needed: Double = reach * most + travel + 0.5 * aspect * tilt
            let room: Double = reach > 0 ? max(0, 0.494 - reach) / max(1e-6, needed) : 1
            // Lettering close to the edge leaves the camera no room to go closer. A lively camera steps back instead, only
            // as far as it moves, and shows the stage around the picture. In calm passages the picture fills the frame.
            isPoster = room < 0.4 && sway >= 0.024
            own = camera(isPoster ? 0.55 : min(0.62, room))
            if isPoster {
                // Undoes the zoom, and makes room for the path, the lean and the push on a beat at this energy.
                let back = zip(moments, cover).map { (time: Double, zoomed: Double) -> Double in -2 * zoomed - (zoom + punch) * at(drive, time) }
                own.append(Self.route(track("stage.back", moments, back, 0.0004), "scale", 0.55))
            }
        }

        // MARK: Behind
        let fills = !s.framed || isPoster || s.level >= 1 && (s.rect[0] > 0.004 || s.rect[1] > 0.004)
        if s.composition == "protogen" && s.level == 0 || !fills { add("solid", [("color", [0, 0, 0, 1])]) } else {
            var used: [Int] = []
            for scene in s.scenes where !used.contains(scene.palette) { used.append(scene.palette) }
            for (n, index) in used.prefix(4).enumerated() {
                guard s.palettes.indices.contains(index) else { throw DirectorError("Unknown palette.") }
                // Behind a glowing face, and beside a picture, the colours stay deep.
                let p = s.palettes[index], deep = s.composition == "protogen" || s.framed
                let tone = deep ? [Self.deep(p[0], 0.13), Self.deep(p[1], 0.44), p[2], Self.deep(p[3], 0.58)] : p.map(Self.readable)
                let image = asset("stage", key: [1, colours(tone), .int(s.seed), .int(n)] + size, draw: "backdrop", [colours(tone), .int(((s.seed % 100_000) + 100_000) % 100_000 * 31 + n)] + size)
                var fields: [(String, PyValue)] = [("asset", image), ("values", .dict(PyDict([("vignette", 0.2), ("hue", 0.0)]))),
                                                   ("routes", .list(camera(1) + light + (tint > 0 ? [Self.route("stage.hue", "hue", .float(tint))] : [])))]
                if n > 0 { fields.insert(("curves", .dict(PyDict([("opacity", Self.sceneCurve(s.scenes, s.duration) { $0.palette == index ? 1 : 0 })]))), at: 1) }
                add("image", fields)
            }
        }

        // Shapes between the background and what is in front of it.
        if s.level >= 1, fills {
            let side = Int((hypot(w, h) / 2).rounded(.up)) * 2, d = Double(side)
            var motifs: [(name: String, palette: Int)] = []
            for scene in s.scenes where scene.motif != "none" && !motifs.contains(where: { $0 == (scene.motif, scene.palette) }) { motifs.append((scene.motif, scene.palette)) }
            for (n, motif) in motifs.prefix(s.level >= 2 ? 6 : 2).enumerated() {
                let spins = Self.spinning.contains(motif.name), square: [PyValue] = spins ? [.int(side), .int(side)] : size, colours = colours(s.palettes[motif.palette])
                let image = asset("motif", key: [.int(Director.version), 3, .str(motif.name), colours, .int(s.seed), .list(square), .int(s.height), true],
                                  draw: "motif_image", [.str(motif.name), colours, .int(s.seed + n)] + square + [.int(s.height), true])
                let strength = (0.16 + 0.12 * Double(s.level)) * (s.framed ? 0.7 : 1)
                let opacity = Self.sceneCurve(Array(zip(s.scenes, s.drives)).map(\.0), s.duration) { scene in
                    (scene.motif, scene.palette) == motif ? strength * (0.35 + 0.65 * s.drives[min(scene.index, s.drives.count - 1)]) : 0
                }
                var curves = PyDict([("opacity", opacity)]), values = PyDict([("scale", 1.0)])
                var routes = camera(1.5, covers: false) + [Self.route("stage.flash", "opacity", .float(pyRound(min(0.3, 0.55 * setting("flash")), 4)))]
                var fields: [(String, PyValue)] = [("asset", image)]
                if spins {
                    let place: [Double] = [(1 - d / w) / 2, (1 - d / h) / 2, d / w, d / h]
                    fields.append(("rect", .list(place.map { PyValue.float(pyRound($0, 5)) })))
                    if isMoving {
                        // One round in 24 loops of the camera, with the music rather than with the clock.
                        routes.removeAll { $0["parameter"] == "rotation" }
                        let turned = steady.map { value -> Double in
                            let way: Double = n % 2 == 1 ? -1 : 1
                            let turns: Double = value / (loop * 24) * way + 0.5, part: Double = turns - turns.rounded(.down)
                            return (abs(part - 0.5) * 4 - 1) * 1.5
                        }
                        curves["rotation"] = Self.simplify(times, turned, 0.0015)
                    }
                } else { values["scale"] = 1.08 }
                fields += [("curves", .dict(curves)), ("values", .dict(values)), ("routes", .list(routes))]
                add("image", fields)
            }
        }

        // MARK: Artwork
        if s.framed, let plate = s.plate {
            let shine = isStill ? [] : [Self.route("stage.flash", "exposure", .float(pyRound(brightness * 0.55, 4)))]
            own += shine
            add("image", [("asset", plate), ("rect", .list(s.rect.map { .float($0) })), ("routes", .list(own))])
        }

        // MARK: Stage light
        let first = s.scenes[0].palette, accents = [3, 1, 2].map { Self.deep(s.palettes[first][$0], 1, 0.6) }
        // The lights change colour with the scene: as far around the wheel as its palette is from the first.
        let far = r.plan["controls"]?["aesthetic"]?.string == "wild" ? 2.09 : 0.7
        let coloured = Self.sceneCurve(s.scenes, s.duration) { scene in
            let turn: Int = (((scene.palette - first) % 3) + 3) % 3
            return Double(turn) * far
        }
        if !isStill, setting("wash") > 0, !(s.composition == "protogen" && s.level == 0) {
            let voice = s.channels["vocalActivity"] ?? energy, backing = s.channels["backing"] ?? s.channels["instrument"] ?? s.channels["brightness"] ?? energy
            let sung: [Double] = zip(voice, energy).map { (a: Double, b: Double) -> Double in a * (0.5 + 0.5 * b) }
            let sources: [[Double]] = [smooth(bass, slow), smooth(backing, 0.4), smooth(drums, slow), smooth(sung, 0.25)]
            let hasVisor = s.hasFace && s.visor.count == 3
            var places: [(Double, Double)] = [(0.22, 0.80), (0.80, 0.24), (0.74, 0.86), hasVisor ? (s.visor[0], s.visor[1]) : (0.5, 0.42)]
            for (n, point) in s.points.prefix(2).enumerated() {
                if let u = point["x"]?.number, let v = point["y"]?.number { places[n] = (s.rect[0] + u * s.rect[2], s.rect[1] + v * s.rect[3]) }
            }
            let image = asset("soft-light", key: [1], draw: "soft_light", []), much = setting("wash") * (s.framed ? 0.8 : 1)
            for n in 0..<4 {
                let colour = accents[[1, 2, 0, 2][n]], wide = [1.15, 1.0, 0.62, 0.72][n] * (w > h ? 1 : 1.35), tall = wide * w / h * 0.92
                let most: Double = much * [1.0, 0.85, 0.8, 0.55][n]
                let opacity: [Double] = zip(open, sources[n]).map { (a: Double, b: Double) -> Double in
                    let lit: Double = 0.22 + 0.78 * b
                    return pyRound(most * a * lit, 4)
                }
                var curves = PyDict([("opacity", Self.simplify(times, opacity, 0.01)), ("hue", coloured)])
                if isMoving {
                    let reach = min(0.24, sway * 5.5), turn = Double(n) * 1.9
                    func drift(_ size: Double, _ speed: Double) -> [Double] {
                        zip(steady, open).map { (beat: Double, amount: Double) -> Double in
                            let angle: Double = speed * Double.pi * beat / (loop * 2) + turn
                            return size * amount * sin(angle)
                        }
                    }
                    curves["x"] = Self.simplify(times, drift(reach, 2), 0.0015)
                    curves["y"] = Self.simplify(times, drift(reach * 0.55, 4), 0.0015)
                }
                let place: [Double] = [places[n].0 - wide / 2, places[n].1 - tall / 2, wide, tall]
                add("image", [("asset", image), ("rect", .list(place.map { PyValue.float(pyRound($0, 5)) })),
                              ("color", .list(colour.map { PyValue.float($0) } + [1])), ("curves", .dict(curves)),
                              ("routes", tint > 0 && !s.framed ? [Self.route("stage.hue", "hue", .float(tint))] : [])])
            }
        }
        if !isStill, setting("beams") > 0, s.level >= 1 {
            let image = asset("beam", key: [1], draw: "beam", []), much = setting("beams")
            // Only energetic scenes have beams, and neighbours take turns on the beat.
            let gate = smooth(drive.map { min(1, max(0, ($0 - 0.42) / 0.3)) }, 0.2), bar: Double = s.frequency < 2 ? 4 : 2
            let turns = smooth(steady.map { (beat: Double) -> Double in 0.5 + 0.5 * sin(Double.pi * beat / bar) }, 0.1)
            for n in 0..<4 {
                let colour = accents[n % 3].map { 0.25 + 0.75 * $0 }, centre = [0.10, 0.36, 0.64, 0.90][n], tall = 2.7, wide = tall * h / w
                let opacity: [Double] = gate.indices.map { (i: Int) -> Double in
                    let turn: Double = n % 2 == 0 ? turns[i] : 1 - turns[i], hit: Double = max(flash[i], 0.6 * drums[i])
                    let lit: Double = 0.30 + 0.42 * turn + 0.28 * hit
                    return much * gate[i] * lit
                }
                var curves = PyDict([("opacity", Self.simplify(times, smooth(opacity, slow * 0.4), 0.01)), ("hue", coloured)])
                let rest = [-0.42, -0.14, 0.14, 0.42][n]
                if isMoving {
                    curves["rotation"] = Self.simplify(times, steady.map { (beat: Double) -> Double in
                        let angle: Double = 2 * Double.pi * beat / loop + Double(n) * Double.pi / 2
                        return rest + 0.36 * sin(angle)
                    }, 0.003)
                } else { curves["rotation"] = [.dict(PyDict([("time", 0), ("value", .float(rest))]))] }
                let place: [Double] = [centre - wide / 2, -0.07 - tall / 2, wide, tall]
                add("image", [("asset", image), ("rect", .list(place.map { PyValue.float(pyRound($0, 5)) })),
                              ("color", .list(colour.map { PyValue.float($0) } + [1])), ("curves", .dict(curves))])
            }
        }
        if !isStill, setting("sparks") > 0, s.level >= 1, !(s.composition == "protogen" && s.level < 2) {
            let amount = drive.indices.map { (i: Int) -> Double in
                let lively: Double = 0.12 + 0.6 * drive[i] + 0.28 * drums[i] * drive[i]
                return setting("sparks") * lively
            }
            add("particles", [("color", .list(accents[2].map { .float($0) } + [.float(s.framed ? 0.5 : 0.75)])), ("curves", .dict(PyDict([("emission", Self.simplify(times, smooth(amount, 0.2), 0.03))]))),
                              ("values", .dict(PyDict([("fall", .float(s.fall ?? -0.6))])))])
        }

        // In front of the light: the picture's subject, and its lettering, exactly over themselves.
        for picture in s.framed && !isStill ? [s.subject, s.overlay] : [s.overlay] {
            if let picture, s.framed { add("image", [("asset", picture), ("rect", .list(s.rect.map { .float($0) })), ("routes", .list(own))]) }
        }
    }
}
