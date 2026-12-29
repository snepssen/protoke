import Foundation
import ProtokeNumerics
import ProtokeProject

/// `director.compile_plan`: a scene plan and its analysis compiled to the
/// layers and signals of composition recipe v1.
///
/// Generated images are not drawn here. Each is named exactly as Python names
/// it (`<name>-<sha256 of the drawing key>.png` in the cache folder) and listed
/// in `assets` with the drawing function and its arguments, so the caller draws
/// only the ones that do not exist yet.
public struct DirectorCompiler {
    public struct Request {
        public var plan: PyDict, structure: PyDict
        public var cover: String?, lyrics: String?, face: String?, equaliser: String?
        public var artwork: PyValue = .none
        public var acoustic = false
        public var cache: String
        public var duration: PyValue

        public init(plan: PyDict, structure: PyDict, cover: String? = nil, lyrics: String? = nil, face: String? = nil, equaliser: String? = nil,
                    artwork: PyValue = .none, acoustic: Bool = false, cache: String, duration: PyValue) {
            (self.plan, self.structure, self.cover, self.lyrics, self.face, self.equaliser) = (plan, structure, cover, lyrics, face, equaliser)
            (self.artwork, self.acoustic, self.cache, self.duration) = (artwork, acoustic, cache, duration)
        }
    }

    public struct Composition {
        public var layers: [PyValue] = [], signals: [PyValue] = [], assets: [PyValue] = []
        public var dictionary: PyDict {
            PyDict([("layers", .list(layers)), ("signals", .list(signals)), ("assets", .list(assets))])
        }
    }

    struct Motion { let push, rotate, pulse, distort: Double }
    static let motion: [String: Motion] = [
        "simple": Motion(push: 0.03, rotate: 0.0, pulse: 0.6, distort: 0.0),
        "elegant": Motion(push: 0.05, rotate: 0.01, pulse: 0.7, distort: 0.15),
        "lovely": Motion(push: 0.04, rotate: 0.015, pulse: 1.0, distort: 0.1),
        "wild": Motion(push: 0.09, rotate: 0.04, pulse: 1.5, distort: 1.4),
    ]
    static let spinning: Set<String> = ["rings", "arcs", "rays", "rays-soft", "orbs", "petals", "shards"]

    let r: Request
    var out = Composition()
    var times: [Double] = []

    private init(_ request: Request) { r = request }

    public static func compile(_ request: Request) throws -> Composition {
        var compiler = DirectorCompiler(request)
        try compiler.run()
        return compiler.out
    }

    // MARK: Assets, layers and signals

    mutating func asset(_ name: String, key: [PyValue], draw function: String, _ arguments: [PyValue]) -> PyValue {
        let digest = FileIdentity.sha256(of: PyValue.list(key).dumpedASCII()).prefix(20)
        let path = PyValue.str((r.cache as NSString).appendingPathComponent("\(name)-\(digest).png"))
        if !out.assets.contains(where: { $0["path"] == path }) {
            out.assets.append(.dict(PyDict([("path", path), ("function", .str(function)), ("arguments", .list(arguments))])))
        }
        return path
    }

    mutating func signal(_ name: String, _ values: [Double], _ tolerance: Double = 0.01) -> PyValue {
        out.signals.append(.dict(PyDict([("id", .str(name)), ("stem", "master"), ("feature", .str(name)),
                                         ("values", Self.simplify(times, values, tolerance))])))
        return .str(name)
    }

    mutating func add(_ kind: String, _ fields: [(String, PyValue)]) {
        out.layers.append(.dict(PyDict([("kind", .str(kind))] + fields)))
    }

    static func route(_ signal: PyValue, _ parameter: String, _ amount: PyValue) -> PyValue {
        .dict(PyDict([("signal", signal), ("parameter", .str(parameter)), ("combine", "add"), ("amount", amount)]))
    }

    /// `str(Path(path).resolve())`: symbolic links resolved, missing tails kept.
    static func resolved(_ path: String) -> String {
        #if os(Windows)
        return ProjectManifest.realPath(path)
        #else
        var parts: [String] = []
        var head = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
        while true {
            if let real = realpath(head, nil) {
                defer { free(real) }
                let base = String(cString: real)
                return parts.isEmpty ? base : (base == "/" ? "" : base) + "/" + parts.reversed().joined(separator: "/")
            }
            let name = (head as NSString).lastPathComponent
            let parent = (head as NSString).deletingLastPathComponent
            if parent == head { return path }
            parts.append(name)
            head = parent
        }
        #endif
    }

    // MARK: Curves

    /// `_simplify(times, values, tol)`.
    static func simplify(_ times: [Double], _ values: [Double], _ tolerance: Double) -> PyValue {
        let n = min(times.count, values.count)
        let t = (0..<n).map { pyRoundInt(times[$0] * 1e6) }
        func point(_ time: Int, _ value: PyValue) -> PyValue { .dict(PyDict([("time", .int(time)), ("value", value)])) }
        if n <= 2 { return .list((0..<n).map { point(t[$0], .float(pyRound(values[$0], 4))) }) }
        var keep = [0], anchor = 0
        values.withUnsafeBufferPointer { v in
            t.withUnsafeBufferPointer { t in
                for i in 2..<n {
                    let t0 = t[anchor], v0 = v[anchor], rise = v[i] - v0, run = Double(t[i] - t0)
                    var ok = true
                    for j in (anchor + 1)..<i where abs(v0 + rise * Double(t[j] - t0) / run - v[j]) > tolerance {
                        ok = false
                        break
                    }
                    if !ok {
                        keep.append(i - 1)
                        anchor = i - 1
                    }
                }
            }
        }
        keep.append(n - 1)
        var points: [PyValue] = [], last = Int.min
        for i in keep where t[i] > last {
            // Python's clamp returns the integer bound itself.
            let v = values[i]
            points.append(point(t[i], v >= 64 ? 64 : v <= -64 ? -64 : .float(pyRound(v, 4))))
            last = t[i]
        }
        return .list(points)
    }

    struct Scene {
        let index: Int, start: Double, end: Double, depth: Double, particles: Double
        let camera: String, fade: Double, motif: String, palette: Int, label: PyValue
        let budgetCamera: Double?, budgetLyric: Double?, pitchFollow: Bool, sustained: Bool

        init(_ s: PyValue) throws {
            func number(_ key: String) throws -> Double {
                guard let v = s[key]?.number else { throw DirectorError("A scene has no \(key).") }
                return v
            }
            index = Int(try number("index")); start = try number("start"); end = try number("end")
            depth = try number("depth"); particles = try number("particles"); palette = Int(try number("palette"))
            guard let camera = s["camera"]?.string, let motif = s["motif"]?.string,
                  let fade = s["transition"]?["seconds"]?.number, let label = s["label"] else {
                throw DirectorError("A scene is incomplete.")
            }
            self.camera = camera; self.motif = motif; self.fade = fade; self.label = label
            budgetCamera = s["budget"]?["camera"]?.number
            budgetLyric = s["budget"]?["lyric"]?.number
            pitchFollow = s["typography"]?["pitchFollow"]?.truthy ?? false
            sustained = s["vocalDelivery"]?.string == "sustained"
        }
    }

    /// `_scene_curve(scenes, value_of, duration)`.
    static func sceneCurve(_ scenes: [Scene], _ duration: Double, _ value: (Scene) -> Double) -> PyValue {
        var points: [(Double, Double)] = []
        for (k, s) in scenes.enumerated() {
            let v = value(s), fade = k > 0 ? s.fade : 0
            if k > 0 && fade > 0 {
                points.append((max(s.start - fade / 2, points.last.map { $0.0 + 1e-3 } ?? 0), points.last?.1 ?? v))
                points.append((s.start + fade / 2, v))
            } else {
                if let last = points.last { points.append((max(s.start - 1e-3, last.0 + 1e-4), last.1)) }
                points.append((s.start, v))
            }
        }
        points.append((duration, points.last?.1 ?? 0))
        var list: [PyValue] = [], last = Int.min
        for (t, v) in points {
            let us = pyRoundInt(max(0.0, t) * 1e6)
            if us > last {
                list.append(.dict(PyDict([("time", .int(us)), ("value", .float(pyRound(v, 4)))])))
                last = us
            }
        }
        return .list(list)
    }

    /// `_camera(...)`: x, y, scale and rotation curves.
    static func camera(_ scenes: [Scene], _ duration: Double, travel: Double, push: Double, rotate: Double,
                       base: Double, aspect: Double) -> PyDict {
        let step = 0.25
        var ts: [Double] = [], xs: [Double] = [], ys: [Double] = [], ss: [Double] = [], rs: [Double] = []
        var t = 0.0, k = 0
        while t <= duration {
            while k + 1 < scenes.count && t >= scenes[k + 1].start { k += 1 }
            let s = scenes[k]
            let u = (t - s.start) / max(1e-3, s.end - s.start)
            let ph = Double(s.index) * 1.7
            var x = 0.0, y = 0.0, rot = 0.0, sc = base
            switch s.camera {
            case "drift": x = travel * sin(t / 7 + ph); y = travel * 0.6 * cos(t / 9 + ph)
            case "push": sc += push * min(1, u * 1.5); x = travel * 0.4 * sin(t / 5 + ph)
            case "creep": sc += push * 0.8 * power(u, 2)
            case "orbit":
                x = travel * cos(t / 4 + ph); y = travel * 0.7 * sin(t / 4 + ph)
                rot = rotate * sin(t / 6 + ph)
            case "float": y = travel * 0.8 * sin(t / 6 + ph)
            case "pull": sc += push * 0.6 * (1 - u)
            default: break
            }
            if let gain = s.budgetCamera { x *= gain; y *= gain; rot *= gain; sc = base + (sc - base) * gain }
            ts.append(t); xs.append(x); ys.append(y); ss.append(sc); rs.append(rot)
            t += step
        }
        func smooth(_ v: [Double]) -> [Double] {
            v.indices.map { i in
                let window = v[max(0, i - 3)..<min(v.count, i + 4)]
                return pySum(window) / Double(window.count)
            }
        }
        xs = smooth(xs); ys = smooth(ys); ss = smooth(ss); rs = smooth(rs)
        for i in ss.indices {
            let r = rs[i]
            ss[i] = max(ss[i], abs(cos(r)) + aspect * abs(sin(r)) + 2 * max(abs(xs[i]), abs(ys[i])) + 0.003)
        }
        return PyDict([("x", simplify(ts, xs, 0.0005)), ("y", simplify(ts, ys, 0.0005)),
                       ("scale", simplify(ts, ss, 0.0005)), ("rotation", simplify(ts, rs, 0.0005))])
    }

    /// `bounded_pulse(values, grid, frequency, decay)`.
    static func boundedPulse(_ values: [Double], _ grid: Double, _ frequency: Double, _ decay: Double) -> [Double] {
        let interval = Int((1 / (frequency * grid)).rounded(.up))
        let ramp = (0..<Int((0.55 / grid).rounded(.up))).map { exp(-Double($0) * grid / decay) }
        var envelope = [Double](repeating: 0, count: values.count)
        var last = -interval
        for i in values.indices where values[i] - (i > 0 ? values[i - 1] : 0) > 0.3 && i - last >= interval {
            for j in 0..<min(ramp.count, values.count - i) { envelope[i + j] = max(envelope[i + j], ramp[j] * values[i]) }
            last = i
        }
        return envelope
    }

    /// A centred moving average of `2 * reach + 1` samples with held edges
    /// (`np.convolve` of the edge-padded values with a constant kernel).
    static func average(_ values: [Double], reach: Int) -> [Double] {
        let count = values.count, width = 2 * reach + 1
        guard count > 0 else { return [] }
        let padded = [Double](repeating: values[0], count: reach) + values + [Double](repeating: values[count - 1], count: reach)
        let kernel = [Double](repeating: 1 / Double(width), count: width)
        return padded.withUnsafeBufferPointer { p in
            kernel.withUnsafeBufferPointer { k in
                (0..<count).map { dot(p.baseAddress! + $0, k.baseAddress!, width) }
            }
        }
    }

    // MARK: Compile

    private mutating func stage(_ layout: PyDict, cover: String?, artwork: PyValue) {
        let plate = artwork["protection"]?["plate"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? cover
        if let rect = layout["artFrame"], !rect.isNone, let plate, !plate.isEmpty {
            add("image", [("asset", .str(Self.resolved(plate))), ("rect", rect)])
        } else {
            add("solid", [("color", [0, 0, 0, 1])])
        }
    }

    private mutating func run() throws {
        let p = r.plan
        let modern = p["schema"]?.string == DirectorInputs.planSchema
        let layout = p["layout"]?.dictValue ?? PyDict()
        let composition = layout["composition"]?.string ?? ""
        let karaoke = !composition.isEmpty
        let lyrics = r.lyrics.flatMap { $0.isEmpty ? nil : $0 }
        let face = r.face.flatMap { $0.isEmpty ? nil : $0 }
        let equaliser = r.equaliser.flatMap { $0.isEmpty ? nil : $0 }
        let performers = [("waveform", equaliser), ("visor", face)]
        if p["still"]?.truthy ?? false {
            stage(layout, cover: r.cover, artwork: r.artwork)
            for (kind, path) in performers + [("text", lyrics)] {
                if let path { add(kind, [("asset", .str(Self.resolved(path)))]) }
            }
            return
        }

        // Plan
        guard let ctl = p["controls"], let limits = p["limits"], let format = p["format"],
              let aesthetic = ctl["aesthetic"]?.string, let motion = Self.motion[aesthetic],
              let palettes = Director.palettes[aesthetic],
              let intensity = Director.intensity[ctl["intensity"]?.string ?? ""],
              let level = Director.creativity[ctl["creativity"]?.string ?? ""],
              let formatWidth = format["width"]?.number, let formatHeight = format["height"]?.number,
              case .int(let seed)? = p["seed"], let duration = r.duration.number,
              let planPalette = p["palette"]?.listValue, planPalette.count >= 4,
              let maxExposure = limits["maxExposureStep"], let maxExposureStep = maxExposure.number,
              let frequency = limits["maxLuminancePulsesPerSecond"]?.number,
              let cameraTravel = limits["cameraTravel"]?.number,
              let scenes = try p["scenes"]?.listValue?.map(Scene.init), !scenes.isEmpty else {
            throw DirectorError("The plan is incomplete.")
        }
        guard !modern || scenes.allSatisfy({ $0.budgetCamera != nil && $0.budgetLyric != nil }) else {
            throw DirectorError("A scene has no budget.")
        }
        let palette = planPalette.map { $0.listValue?.compactMap(\.number) ?? [] }
        let creativity = ctl["creativity"]!.string!
        let reducedMotion = ctl["reducedMotion"]?.truthy ?? false
        let minimal = composition == "protogen" && creativity == "low"
        let portrait = formatHeight > formatWidth
        let long = modern ? 1280 : 1920, short = modern ? 720 : 1080
        let (W, H) = portrait ? (short, long) : (long, short)
        let (w, h) = (Double(W), Double(H))
        let depth = intensity * (reducedMotion ? 0.3 : 1)

        // Analysis
        guard let grid = r.structure["grid"]?.number, let table = r.structure["channels"]?.dictValue else {
            throw DirectorError("The structure has no grid or channels.")
        }
        var ch: [String: [Double]] = [:]
        for key in table.keys {
            let values = table[key]!.listValue?.map(\.number) ?? []
            guard !values.contains(nil) else { throw DirectorError("Channel \(key) is not numeric.") }
            ch[key] = values.map { $0! }
        }
        func channel(_ key: String) throws -> [Double] {
            guard let values = ch[key] else { throw DirectorError("The structure has no \(key) channel.") }
            return values
        }
        let count = try channel("energy").count
        guard ch.values.allSatisfy({ $0.count == count }) else { throw DirectorError("The channels differ in length.") }
        times = (0..<count).map { Double($0) * grid }
        let g = times
        func perScene(_ value: (Scene) -> Double) -> [Double] {
            var values = [Double](repeating: 0, count: count)
            for s in scenes { for i in 0..<count where g[i] >= s.start && g[i] < s.end { values[i] = value(s) } }
            return values
        }
        func smooth(_ values: [Double], _ seconds: Double = 0.15) -> [Double] {
            Self.average(values, reach: max(1, pyRoundInt(seconds / grid)))
        }
        func product(_ a: [Double], _ b: [Double]) -> [Double] { zip(a, b).map { $0 * $1 } }
        let sceneDepth = Self.average(perScene(\.depth), reach: max(1, Int(1.0 / grid)))

        // Signals
        let tempo = p["tempo"].flatMap { $0.truthy ? $0.number : nil } ?? 120
        let useBeats = tempo / 60 <= frequency && aesthetic == "wild"
        var pulse = try channel(useBeats ? "beatPulse" : "downbeatPulse")
        if modern { pulse = Self.boundedPulse(pulse, grid, frequency, useBeats ? 0.12 : 0.25) }
        let bass = signal("drive.bass", product(smooth(try channel("bass")), sceneDepth))
        let drums = signal("drive.drums", product(smooth(try channel("drums"), 0.07), sceneDepth))
        let energy = signal("drive.energy", smooth(try channel("energy")))
        let pulses = signal("drive.pulse", product(pulse, sceneDepth), 0.02)
        let beat = signal("drive.beat", product(try channel("beatPulse"), sceneDepth), 0.02)
        let bright = signal("drive.brightness", product(try channel("brightness"), sceneDepth))
        let tension = signal("drive.tension", try channel("tension"))
        var backing = bright, atmosphere = energy
        if modern, let values = ch["backing"] { backing = signal("drive.backing", product(smooth(values, 0.55), sceneDepth)) }
        if modern, let values = ch["instrument"] { atmosphere = signal("drive.instrument", product(smooth(values, 0.65), sceneDepth)) }

        // Artwork frame
        let framed = p["background"]?.string == "artwork"
        let art = r.artwork.truthy ? r.artwork : .dict(PyDict())
        let protection = framed ? art.get("protection", .dict(PyDict())) : .dict(PyDict())
        // `nil` alone would read as Python's None, a value, not an absent one.
        func path(_ value: PyValue) -> PyValue? { value.truthy ? value : Optional<PyValue>.none }
        let stationary = protection.truthy || modern && framed
        let still = protection["mode"]?.string == "static" || modern && ctl["artwork"]?.string == "static"
        let whole: PyValue = [0, 0, 1, 1]
        var artRect = whole
        let source = path(art.get("source"))
        if stationary, let source {
            guard let sw = source["width"]?.number, let sh = source["height"]?.number else { throw DirectorError("The artwork has no size.") }
            let ratio = (sw / sh) / (w / h)
            let width = ratio < 1 ? ratio : 1.0, height = 1 / ratio < 1 ? 1 / ratio : 1.0
            artRect = .list([.float((1 - width) / 2), .float((1 - height) / 2), .float(width), .float(height)])
        }
        if modern && framed {
            let frame = path(layout.get("artFrame")) ?? whole
            if karaoke || source == nil {
                artRect = frame
            } else {
                artRect = .list(Director.contain(frame.listValue!.map { $0.number! }, source: source!, width: w, height: h).map { .float($0) })
            }
        }
        guard let rect = artRect.listValue?.compactMap(\.number), rect.count == 4 else { throw DirectorError("The artwork frame is invalid.") }

        let camera = Self.camera(scenes, duration, travel: cameraTravel * (framed ? 0.6 : 1),
                                 push: motion.push * (0.5 + depth) * (reducedMotion ? 0 : 1) * (framed ? 0.4 : 1),
                                 rotate: motion.rotate * depth * (framed ? 0.5 : 1), base: framed ? 1.025 : 1.06,
                                 aspect: max(w, h) / min(w, h))
        let exposure = min(maxExposureStep, 0.08 * depth * motion.pulse)
        let subject = path(art.get("subject"))
        let cutOut = subject != nil && framed
        var backgroundRoutes: [PyValue]
        if modern {
            backgroundRoutes = [Self.route(pulses, "exposure", .float(pyRound(exposure * 0.68, 4))),
                                Self.route(atmosphere, "light", .float(pyRound(0.075 * depth, 4)))]
        } else {
            backgroundRoutes = [Self.route(pulses, "exposure", .float(pyRound(exposure, 4))),
                                Self.route(energy, "light", .float(pyRound(0.12 * depth, 4))),
                                Self.route(tension, "scale", .float(pyRound(0.04 * depth, 4)))]
            if motion.distort != 0 && !cutOut {
                backgroundRoutes.append(Self.route(bass, "distortion", .float(pyRound(motion.distort * depth, 4))))
            }
        }
        let routes = PyValue.list(backgroundRoutes)
        let accentValue = planPalette[3], accent = palette[3]
        let size: [PyValue] = [.int(W), .int(H)]
        func colours(_ list: [[Double]]) -> PyValue { .list(list.map { .list($0.map { .float($0) }) }) }
        func vignette(_ amount: Double) -> PyValue { .dict(PyDict([("vignette", .float(amount))])) }

        if let given = p["stage"]?.dictValue {
            try drawStage(.init(settings: given, scenes: scenes, drives: p["scenes"]!.listValue!.map { $0["drive"]?.number ?? 0.5 }, channels: ch, duration: duration, frequency: frequency,
                                exposure: maxExposureStep, width: W, height: H, rect: rect, framed: framed, treatment: ctl["artwork"]?.string ?? "protect", composition: composition, level: level,
                                reducedMotion: reducedMotion, seed: seed, palettes: palettes, plate: path(protection.get("plate")) ?? r.cover.map { .str($0) },
                                overlay: path(protection.get("overlay")), subject: subject, text: protection["text"]?.listValue ?? [], isSearched: protection["searched"] == .bool(true) || protection.get("text").truthy, points: art["lightPoints"]?.listValue ?? [],
                                hasFace: face != nil, visor: layout["visor"]?.listValue?.compactMap(\.number) ?? [], fall: p["themes"]?.listValue?.first?["fall"]?.number))
        }
        let performance = p["performance"]?.dictValue, isStaged = p["stage"] != nil || performance != nil

        // Background
        let background = path(protection.get("plate")) ?? path(art.get("background")) ?? r.cover.flatMap { $0.isEmpty ? nil : .str($0) }
        if isStaged {} else if framed, let background {
            if stationary {
                if !pyEquals(artRect, whole) && !karaoke {
                    if modern {
                        let colour = palette[0]
                        let sourceColour = art["palette"]?.listValue?.first?["rgb"]?.listValue?.compactMap(\.number) ?? colour
                        let base = zip(colour, sourceColour).map { pyRound(0.031 + 0.20 * $0 + 0.11 * $1, 4) }
                        let tone: PyValue = .list([.list(base.map { .float($0) }), .list(palette[1].map { .float(0.067 + 0.27 * $0) }),
                                                   planPalette[2], planPalette[3]])
                        let surround = asset("artwork-surround", key: [1, tone, .int(seed)] + size,
                                             draw: "backdrop", [tone, .int(seed)] + size)
                        add("image", [("asset", surround)])
                    } else {
                        add("solid", [("color", .list(planPalette[0].listValue! + [1]))])
                    }
                }
                add("image", [("asset", background), ("rect", artRect)])
                if modern && !still && ctl["artwork"]?.string == "depth" && !reducedMotion, let safe = path(protection.get("safeMotion")) {
                    let phase = Double(pyMod(seed, 223)) * 0.071
                    let gesture = smooth(perScene { $0.budgetCamera! * $0.depth }, 0.65)
                    let reachX = 0.0052 * rect[2] * min(1, depth), reachY = 0.0032 * rect[3] * min(1, depth)
                    let x: [Double] = zip(g, gesture).map { (t: Double, m: Double) -> Double in reachX * sin(0.68 * t + phase) * m }
                    let y: [Double] = zip(g, gesture).map { (t: Double, m: Double) -> Double in reachY * sin(0.49 * t + 0.6 * phase) * m }
                    add("image", [("asset", safe), ("rect", artRect),
                                  ("curves", .dict(PyDict([("x", Self.simplify(g, x, 0.0003)), ("y", Self.simplify(g, y, 0.0003))])))])
                }
            } else {
                add("image", [("asset", background), ("curves", .dict(camera)), ("routes", routes),
                              ("values", vignette(0.18)), ("lightColor", accentValue)])
            }
        } else if minimal {
            stage(layout, cover: nil, artwork: .none)
        } else if composition == "protogen" {
            let tone: PyValue = .list([.list(palette[0].map { .float(0.018 + 0.15 * $0) }), .list(palette[1].map { .float(0.036 + 0.15 * $0) }),
                                       planPalette[2], .list(accent.map { .float(0.10 + 0.26 * $0) })])
            let sky = asset("visor-atmosphere", key: [1, tone, .int(seed)] + size, draw: "backdrop", [tone, .int(seed)] + size)
            add("image", [("asset", sky), ("routes", routes), ("lightColor", tone.listValue![3])])
        } else {
            func look(_ s: Scene) -> [PyValue] { [modern ? .none : s.label, .int(s.palette)] }
            var used: [[PyValue]] = []
            for s in scenes where !used.contains(look(s)) { used.append(look(s)) }
            used = Array(used.prefix(10))
            for (n, key) in used.enumerated() {
                guard case .int(let index) = key[1], palettes.indices.contains(index) else { throw DirectorError("Unknown palette.") }
                let colours = colours(palettes[index])
                let image = asset("backdrop", key: [.int(Director.version), colours, .int(seed), key[0]] + size,
                                  draw: "backdrop", [colours, .int(seed * 31 + n)] + size)
                var opacity = Self.sceneCurve(scenes, duration) { look($0) == key || n == 0 && !used.contains(look($0)) ? 1 : 0 }
                if modern && n == 0 { opacity = [.dict(PyDict([("time", 0), ("value", 1.0)]))] }
                var curves = camera
                curves["opacity"] = opacity
                add("image", [("asset", image), ("curves", .dict(curves)), ("routes", routes),
                              ("values", vignette(0.22)), ("lightColor", accentValue)])
            }
        }

        // Light around features of the artwork
        if !isStaged && stationary && !still && level >= 1 && (!modern || r.artwork.truthy && protection.get("overlay").truthy) {
            var points = art["lightPoints"]?.listValue ?? []
            if !points.isEmpty && pyMod(seed, 2) != 0 { points.reverse() }
            let (fraction, mix, strength, travel): (Double, Double, Double, Double) = [
                "simple": (0.18, 0.18, 0.055, 0.0), "elegant": (0.24, 0.32, 0.085, 0.003),
                "lovely": (0.43, 0.65, 0.17, 0.008), "wild": (0.35, 0.85, 0.21, 0.013)][aesthetic]!
            for (n, point) in points.prefix(level == 1 && depth < 1 ? 1 : 2).enumerated() {
                guard let px = point["x"]?.number, let py = point["y"]?.number,
                      let rgb = point["rgb"]?.listValue?.compactMap(\.number) else { throw DirectorError("A light point is invalid.") }
                let width = fraction * rect[2], height = width * w / h
                let tint = zip(rgb, n == 0 ? accent : palette[2]).map { PyValue.float(pyRound((1 - mix) * $0 + mix * $1, 3)) }
                let opacity = Self.sceneCurve(scenes, duration) { $0.depth * strength * (0.4 + 0.6 * depth) }
                let place: PyValue = .list([.float(rect[0] + px * rect[2] - width / 2), .float(rect[1] + py * rect[3] - height / 2),
                                            .float(width), .float(height)])
                let light = asset("soft-light", key: [1], draw: "soft_light", [])
                var curves = PyDict([("opacity", opacity)])
                if travel != 0 && !reducedMotion {
                    let offset = Double(n * 2), turn = Double(pyMod(seed, 7))
                    let drift: [Double] = zip(g, sceneDepth).map { (t: Double, m: Double) -> Double in sin(t * 0.45 + offset + turn) * travel * rect[2] * m }
                    curves["x"] = Self.simplify(g, drift, 0.0007)
                }
                add("image", [("asset", light), ("rect", place), ("color", .list(tint + [1])), ("curves", .dict(curves)),
                              ("routes", [Self.route(n == 0 ? pulses : backing, "opacity", .float(min(0.12, strength * 0.5 * depth)))])])
            }
        }

        // Motifs
        if !isStaged && level >= 1 && !stationary && composition != "protogen" {
            var motifs: [(String, Int)] = []
            for s in scenes where s.motif != "none" && !motifs.contains(where: { $0 == (s.motif, s.palette) }) {
                motifs.append((s.motif, s.palette))
            }
            let D = Int((hypot(w, h) / 2).rounded(.up)) * 2, d = Double(D)
            for (n, (motif, index)) in motifs.prefix(level >= 2 ? 6 : 2).enumerated() {
                guard palettes.indices.contains(index) else { throw DirectorError("Unknown palette.") }
                let spins = Self.spinning.contains(motif)
                let square: [PyValue] = spins ? [.int(D), .int(D)] : size
                let colours = colours(palettes[index])
                let image = asset("motif", key: [.int(Director.version), 3, .str(motif), colours, .int(seed), .list(square), .int(H), .bool(framed)],
                                  draw: "motif_image", [.str(motif), colours, .int(seed + n)] + square + [.int(H), .bool(framed)])
                let strength = karaoke ? 0.13 + 0.10 * Double(level) : 0.35 + 0.15 * Double(level)
                let opacity = Self.sceneCurve(scenes, duration) {
                    ($0.motif, $0.palette) == (motif, index) ? strength * (0.5 + 0.5 * $0.depth) : 0
                }
                var curves = PyDict([("opacity", opacity)])
                var layer: [(String, PyValue)] = [("asset", image)]
                var motifRoutes = [Self.route(bass, "glow", .float(pyRound(0.6 * depth, 4)))]
                let values = PyValue.dict(PyDict([("scale", 1.0)]))
                if spins {
                    if !modern || !reducedMotion {
                        let turn = (reducedMotion ? 0.002 : 0.012) * duration * (n % 2 == 1 ? 1 : -1) * (0.4 + depth)
                        curves["rotation"] = [.dict(PyDict([("time", 0), ("value", 0.0)])),
                                              .dict(PyDict([("time", .int(Int(duration * 1e6))), ("value", .float(pyRound(turn, 4)))]))]
                        motifRoutes.append(Self.route(beat, "scale", .float(pyRound(0.035 * depth * motion.pulse, 4))))
                    }
                    layer += [("curves", .dict(curves)), ("values", values),
                              ("rect", .list([(1 - d / w) / 2, (1 - d / h) / 2, d / w, d / h].map { .float(pyRound($0, 5)) }))]
                } else {
                    var amount: PyValue = .float(pyRound(0.18 * depth * motion.pulse, 4))
                    if modern { amount = pyMin(amount, maxExposure) }
                    motifRoutes.append(Self.route(modern ? pulses : beat, "opacity", amount))
                    layer += [("curves", .dict(curves)), ("values", values)]
                }
                add("image", layer + [("routes", .list(motifRoutes))])
            }
        }

        // Foreground subject and rim light
        if !isStaged, let subject, framed {
            var parallax = PyDict()
            if !stationary {
                let lead = reducedMotion ? 1.0 : 1.2
                for key in camera.keys {
                    guard key == "x" || key == "y" else { parallax[key] = camera[key]; continue }
                    parallax[key] = .list(camera[key]!.listValue!.map {
                        .dict(PyDict([("time", $0["time"]!), ("value", .float(pyRound($0["value"]!.number! * lead, 5)))]))
                    })
                }
                add("image", [("asset", subject), ("curves", .dict(parallax)), ("routes", routes),
                              ("values", vignette(0.18)), ("lightColor", accentValue)])
            }
            let sectors = !modern && (!stationary || level > 0) ? art["rim"]?.listValue ?? [] : []
            for (n, sector) in sectors.enumerated() {
                let name = ["bass", "drums", "brightness", "vocalActivity", "bass", "drums"][n % 6]
                var base = product(try ch[name] ?? channel("energy"), sceneDepth)
                if let pitch = ch["vocalPitch"], let activity = ch["vocalActivity"] {
                    for i in 0..<count {
                        let position = (pitch[i] + 1) / 2 * Double(sectors.count - 1)
                        let away = position - Double(n)
                        base[i] = max(base[i] * 0.8, exp(-(away * away) / 0.8) * activity[i])
                    }
                }
                let rim = signal("rim.\(n)", smooth(base).map { min(max($0, 0), 1) })
                let colour = palettes[pyMod(scenes[0].palette + n, palettes.count)][n % 2 == 0 ? 3 : 2]
                let strength = ["simple": 0.10, "elegant": 0.23, "lovely": 0.34, "wild": 0.51][aesthetic]!
                let amount = stationary ? strength * (0.37 + 0.55 * depth) : min(1.0, 0.55 + 0.4 * depth)
                add("image", [("asset", sector), ("color", .list(colour.map { .float($0) } + [1.0])), ("curves", .dict(parallax)),
                              ("rect", artRect), ("values", .dict(PyDict([("opacity", 0.0), ("glow", 0.4)]))),
                              ("routes", [Self.route(rim, "opacity", .float(pyRound(amount, 4)))])])
            }
        }

        // Particles
        if !isStaged && level > 0 && !still && !reducedMotion && (!modern || !framed) && !(composition == "protogen" && level < 2) {
            let fall = p["themes"]?.listValue?.first?["fall"]
                ?? .float(["simple": 0.0, "elegant": -0.4, "lovely": -0.25, "wild": 1.0][aesthetic]!)
            let alpha = stationary ? ["simple": 0.16, "elegant": 0.22, "lovely": 0.36, "wild": 0.52][aesthetic]! : 0.42
            let emission = Self.sceneCurve(scenes, duration) { $0.particles * (0.4 + 0.6 * depth) }
            add("particles", [("rect", artRect), ("color", .list(planPalette[2].listValue! + [.float(alpha)])),
                              ("curves", .dict(PyDict([("emission", emission)]))), ("values", .dict(PyDict([("fall", fall)]))),
                              ("routes", [Self.route(drums, "emission", .float(pyRound(0.32 * depth, 4)))])])
        }

        // Wordless vocal sound: an abstract glyph, never text
        if r.acoustic, performance == nil, !(isStaged && face != nil), let unlabelled = ch["unlabelledVocal"], !modern || level > 0 && !reducedMotion && !framed {
            let activity = ch["vocalActivity"] ?? unlabelled
            var voice = zip(unlabelled, activity).map { $0 * min(max($1, 0), 1) }
            if modern {
                for i in 0..<count {
                    let texture = max(ch["nativeRenewal"]?[i] ?? 0, 0.40 * (ch["nativeFrication"]?[i] ?? 0))
                    voice[i] = min(max(voice[i] * (0.28 + texture), 0), 1)
                }
            }
            let name = signal("vocal.unlabelled", smooth(voice, 0.12))
            let colours = PyValue.list(planPalette)
            let glyph = asset("glyph", key: [.int(Director.version), colours] + size, draw: "glyph_image", [colours] + size)
            add("image", [("asset", glyph), ("rect", modern && face != nil ? [0.08, 0.23, 0.27, 0.25] : [0.3, 0.25, 0.4, 0.32]),
                          ("values", .dict(PyDict([("opacity", 0.0), ("glow", 0.8)]))),
                          ("routes", [Self.route(name, "opacity", karaoke && face != nil ? 0.38 : 0.85),
                                      Self.route(beat, "scale", .float(pyRound(0.08 * depth, 4)))])])
        }

        // Protected artwork text, face and lyrics
        let overlay = path(protection.get("overlay"))
        if modern {
            if let overlay, !isStaged { add("image", [("asset", overlay), ("rect", artRect)]) }
            if !karaoke, lyrics != nil, let box = layout["lyrics"]?.listValue?.compactMap(\.number), box.count == 4 {
                let panel = asset("reading-panel", key: [2], draw: "slate", [])
                add("image", [("asset", panel), ("rect", .list([box[0] - 0.025, box[1] - 0.042, box[2] + 0.050, box[3] + 0.084].map { .float($0) })),
                              ("values", .dict(PyDict([("opacity", framed ? 0.63 : 0.81)])))])
            }
        }
        for (kind, path) in performers {
            if let path { add(kind, [("asset", .str(Self.resolved(path)))]) }
        }
        if !modern, let overlay { add("image", [("asset", overlay), ("rect", artRect)]) }
        if let lyrics {
            var textRoutes = modern ? [] : [Self.route(energy, "glow", .float(pyRound(0.35 * depth, 4)))]
            if let vocalPitch = ch["vocalPitch"], !reducedMotion {
                let activity = smooth(ch["vocalActivity"] ?? [Double](repeating: 1, count: count), 0.18)
                var weight = [Double](repeating: 0, count: count)
                for s in scenes where s.pitchFollow {
                    let value = modern ? s.budgetLyric! : s.sustained ? 1 : 0.55
                    for i in 0..<count where g[i] >= s.start && g[i] < s.end { weight[i] = value }
                }
                let pitch = signal("vocal.pitch", product(product(smooth(vocalPitch), activity), smooth(weight)), 0.01)
                textRoutes.append(Self.route(pitch, "y", modern ? (ctl["pitch"]?.string == "expressive" ? -0.016 : -0.008)
                                             : .float(pyRound(-0.025 * min(1, depth + 0.2), 4))))
            }
            if performance != nil { textRoutes.append(Self.route(pulses, "glow", .float(pyRound(0.8 * (performance!["light"]?.number ?? 1), 4)))) }
            else if isStaged { textRoutes.append(Self.route("stage.flash", "glow", p["stage"]!["glow"] ?? 0)) }
            add("text", [("asset", .str(Self.resolved(lyrics))), ("routes", .list(textRoutes))])
        }
    }
}
