import Foundation
import ProtokeComposition
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// The score of a song and the chain of effects that follows it, from the casting in its plan (`DirectorPerformance`).
///
/// A score holds what the music does and what the plan decides. How high the bars stand and similar choices are constants
/// of the recipe, so changing them makes no new score.
struct PerformanceStage {
    typealias N = ScoreNumbers
    static let version = 2

    let score: PerformanceScore
    /// Names, constants and tracks of the effects in their order, without the constants somebody can set.
    let effects: [PyValue]
    /// What the banks really listen to.
    let banks: [String]

    // MARK: Settings that need no new score

    static let geometry = ["directorBarHeight": (0.48, 0.05, 1.5), "directorBarBaseline": (0.661, 0.05, 0.98), "directorBarReach": (0.351, 0.05, 1.5)]

    /// `stage` of the recipe.
    static func recipe(_ made: PerformanceStage, plan: PyDict, score: String, artwork: StageArtwork?, settings: PyDict) -> PyDict {
        let performance = plan["performance"]!, sets = performance["colours"]?.listValue ?? []
        func dial(_ key: String) -> PyValue { let (standard, low, high) = geometry[key]!; return .float(Look.fraction(settings[key], standard, low, high)) }
        let effects = made.effects.map { row -> PyValue in
            guard row["effect"] == "towers", let effect = row.dictValue else { return row }
            return .dict(effect.with(("values", .dict((effect["values"]?.dictValue ?? PyDict()).with(("barHeight", dial("directorBarHeight")), ("baseline", dial("directorBarBaseline")), ("maxReach", dial("directorBarReach")))))))
        }
        var stage = PyDict([("score", .str(score)), ("effects", .list(effects)), ("colours", .list(Self.colours(sets.first, plan, artwork)))])
        if sets.count > 1 { stage["moods"] = .list(sets.dropFirst().map { .list(Self.colours($0, plan, artwork)) }); stage["mood"] = "mood" }
        if made.score.tracks["dance.x"] != nil { stage["castX"] = "dance.x"; stage["castY"] = "dance.y" }
        if let files = artwork?.files { stage["art"] = .str(files.art); stage["regions"] = .str(files.regions); stage["matte"] = .str(files.matte); stage["letters"] = .str(files.letters) }
        return stage
    }

    private static func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }

    /// The set's nineteen colours after the song's own five. A lamp that is not warm lights up in its own colour.
    private static func colours(_ set: PyValue?, _ plan: PyDict, _ artwork: StageArtwork?) -> [PyValue] {
        let own = (plan["palette"]?.listValue ?? []).map { ($0.listValue ?? []).compactMap(\.number) }.filter { $0.count == 3 }
        let five = (0..<5).map { i in own.isEmpty ? [1, 1, 1] : own[(i + 1) % own.count].map(linear) }
        var rest = (set?.listValue ?? []).map { ($0.listValue ?? []).compactMap(\.number) }
        // The hot sparks come before the strips.
        rest.insert([1, 0.68, 0.22], at: 0)
        while rest.count < 19 { rest.append([1, 1, 1]) }
        if let lamp = artwork?.lamps.first?.colour, lamp.count == 3, !(lamp[0] >= lamp[1] && lamp[1] >= lamp[2] - 0.05 && lamp[0] - lamp[2] > 0.18), let most = lamp.map(linear).max(), most > 0 {
            rest[11] = lamp.map { linear($0) / most }
            rest[12] = lamp.map { 0.35 + 0.58 * linear($0) / most }
        }
        return (five + rest.prefix(19)).map { .list($0.map { .float(pyRound($0, 5)) }) }
    }

    // MARK: Kept with the song

    /// As a project keeps it beside its plan. `key` says what it was made for.
    func saved(_ key: String) -> PyValue {
        .dict(PyDict([("schema", .str(PerformanceScore.schema)), ("key", .str(key)), ("effects", .list(effects)), ("banks", .list(banks.map(PyValue.str))), ("score", .str(String(decoding: score.data(), as: UTF8.self)))]))
    }
    /// The score a project was saved with, whatever this version would make of the song now.
    init?(saved: PyValue?, key: String) {
        guard let saved, saved["schema"]?.string == PerformanceScore.schema, saved["key"]?.string == key, let effects = saved["effects"]?.listValue, !effects.isEmpty,
              let text = saved["score"]?.string, let score = try? PerformanceScore(Data(text.utf8)) else { return nil }
        (self.score, self.effects) = (score, effects)
        banks = saved["banks"]?.listValue?.compactMap(\.string) ?? []
    }

    // MARK: Score

    struct Room {
        /// The character's place and size, and the band the lyrics have, as fractions of the picture.
        let visor: [Double]?, lyrics: (top: Double, bottom: Double)?, format: VideoFormat
        /// Lettering in the picture behind the character, as boxes in the frame.
        var letters: [[Double]] = []
        /// Half of the face's width and height, softly.
        var face: (width: Double, height: Double) {
            let scale = (visor?[2] ?? 0.62) / 0.62, wide = min(Double(format.width), Double(format.height) * 1.35)
            return (0.246 * scale * wide / Double(format.width) / 0.759375, 0.219 * scale * wide / Double(format.height) / 1.35)
        }
        /// How far the character may go before it leaves the picture or reaches the lyrics.
        func limit(_ wanted: Double) -> Double {
            guard let visor else { return 0 }
            let half = (width: face.width * 0.95, height: face.height * 0.76)
            var room = [(min(visor[0], 1 - visor[0]) - half.width) / 0.071, (visor[1] - half.height) / 0.049, (1 - visor[1] - half.height) / 0.049]
            if let lyrics { room.append(lyrics.top > visor[1] ? (lyrics.top - visor[1] - half.height) / 0.049 : (visor[1] - half.height - lyrics.bottom) / 0.049) }
            // It does not dance into lettering. Where it was put on top of some, it stays nearly where it is.
            for box in letters {
                let away = (x: max(box[0] - visor[0], visor[0] - box[2]) - half.width, y: max(box[1] - visor[1], visor[1] - box[3]) - half.height)
                room.append(max(0.25, away.x / 0.071, away.y / 0.049))
            }
            return max(0, min(wanted * min(1, visor[2] / 0.62), room.min()!))
        }
        /// Where strips have the most room: under the face and over the lyrics, or under both.
        var strips: Double {
            guard let lyrics else { return 0.624 }
            if lyrics.bottom < 0.66 { return (lyrics.bottom + 0.97) / 2 }
            let top = visor?[1] ?? 0.16
            return visor.map { $0[1] > lyrics.top } == true ? 0.624 : top + 0.785 * (lyrics.top - top)
        }
    }

    init(plan: PyDict, evidence: ScoreEvidence, seconds: Double, room: Room, artwork: StageArtwork?, ffmpeg: String?, memory: ScoreMemory = ScoreMemory()) throws {
        guard let performance = plan["performance"]?.dictValue, let seed = plan["seed"]?.integer else { throw PreparedState.Unsupported("The scene plan has no performance.") }
        let s = ScoreSignals(evidence, seconds: seconds, ffmpeg: ffmpeg, memory: memory), reduced = performance.flag("reduced"), isLight = performance.text("tier") == "light", light = performance.number("light", 1)
        let scenes = (plan["scenes"]?.listValue ?? []).map { (start: $0["start"]?.number ?? 0, stage: $0["stage"] ?? .none) }
        var build = Builder(count: s.time.count, isReduced: reduced)
        /// A value of each scene, eased over its beginning. The change starts a moment early and is there on time.
        func eased(_ omega: Double, _ value: (PyValue) -> Double) -> [Double] {
            var goal = [Double](repeating: scenes.first.map { value($0.stage) } ?? 0, count: s.time.count)
            for scene in scenes { for i in min(goal.count, max(0, Int((scene.start - 0.30) * N.rate)))..<goal.count { goal[i] = value(scene.stage) } }
            return N.spring(goal, omega)
        }
        func dance(_ time: Double) -> Choreography.Style { scenes.last { $0.start <= time }.flatMap { $0.stage["dance"]?.string }.flatMap(Choreography.Style.init) ?? .automatic }
        let isAlone = scenes.allSatisfy { $0.stage["dance"]?.string ?? "automatic" == "automatic" }
        let hasFace = room.visor != nil
        // Between two banks of bars there is less room to the sides.
        let reach = room.limit(performance.number("move", 1)), bars = eased(3) { $0["gains"]?["towers"]?.number ?? 0 }
        let moves = Choreography(s, amount: reach, reduced: reduced, styles: isAlone ? nil : dance, narrowed: reach > 0.9 ? bars.map { 1 + (0.9 / reach - 1) * min(1, $0) } : nil)
        if (performance["colours"]?.listValue?.count ?? 1) > 1 { build.keep("mood", eased(2.2) { $0["colours"]?.number ?? 0 }) }
        if hasFace {
            for (name, values) in [("x", moves.x), ("y", moves.y), ("roll", moves.roll), ("turn", moves.turn), ("lift", moves.lift), ("size", moves.size)] { build.keep("dance.\(name)", values) }
        }
        var heard: [String] = []
        if performance.text("look") == "hearth", let artwork { Self.picture(&build, s, performance, artwork, reduced, isLight, light, eased) }
        else { heard = try Self.behind(&build, s, performance, scenes.map(\.stage), seed, room, evidence, reduced, isLight, light, eased, ffmpeg, memory) }
        if hasFace { build.add("cast", tracks: ["light": moves.light]) }
        let isPicture = performance.text("look") == "hearth"
        // Only what is brighter than white glows in a picture. Behind a character the lights themselves do.
        build.add("bloom", isPicture ? ["threshold": 1, "knee": 0.13, "amount": (reduced ? 0.18 : 0.29) * light, "radius": 0.76] : ["threshold": 0.68, "knee": 0.2, "amount": 0.33 * light, "radius": 0.64])
        if room.lyrics != nil { build.add("quietlyrics", ["level": 0.09, "amount": 0.97]) }
        effects = build.effects
        banks = heard
        score = PerformanceScore(rate: Int(N.rate), count: s.time.count, seed: seed % 100_000, tracks: build.tracks, events: build.events)
    }

    private struct Builder {
        let count: Int, isReduced: Bool
        var tracks: [String: [Float]] = [:], events: [String: [SIMD4<Float>]] = [:], effects: [PyValue] = []

        /// The name of a curve in the score. Effects that follow the same one share it.
        @discardableResult
        mutating func track(_ name: String, _ values: [Double]) -> String {
            let curve = values.map(Float.init)
            if let same = known[curve]?.first(where: { tracks[$0] == curve }) { return same }
            tracks[name] = curve
            known[curve, default: []].append(name)
            return name
        }
        private var known: [[Float]: [String]] = [:]
        init(count: Int, isReduced: Bool) { (self.count, self.isReduced) = (count, isReduced) }
        /// A curve somebody asks for by its name.
        mutating func keep(_ name: String, _ values: [Double]) {
            let curve = values.map(Float.init)
            tracks[name] = curve
            known[curve, default: []].append(name)
        }
        /// A track that never changes is a constant.
        mutating func add(_ effect: String, _ values: [String: Double] = [:], tracks own: [String: [Double]] = [:], events rows: [SIMD4<Float>] = []) {
            var values = values, names: [String: PyValue] = [:]
            let place = "\(effects.count).\(effect)"
            for name in own.keys.sorted() {
                let curve = own[name]!
                if let first = curve.first, curve.allSatisfy({ $0 == first }) { values[name] = first; continue }
                names[name] = .str(track("\(place).\(name)", curve))
            }
            var row = PyDict([("effect", .str(effect)), ("values", .dict(PyDict(values.keys.sorted().map { ($0, .float(pyRound(values[$0]!, 6))) }))), ("tracks", .dict(PyDict(names.keys.sorted().map { ($0, names[$0]!) })))])
            if !rows.isEmpty { events[place] = rows; row["events"] = .str(place) }
            effects.append(.dict(row))
        }
    }
    private typealias Easing = (Double, (PyValue) -> Double) -> [Double]

    // MARK: Behind a character

    private static func behind(_ build: inout Builder, _ s: ScoreSignals, _ performance: PyDict, _ scenes: [PyValue], _ seed: Int, _ room: Room, _ evidence: ScoreEvidence,
                               _ reduced: Bool, _ isLight: Bool, _ light: Double, _ eased: Easing, _ ffmpeg: String?, _ memory: ScoreMemory) throws -> [String] {
        func gain(_ name: String) -> [Double] { eased(4.5) { $0["gains"]?[name]?.number ?? 0 } }
        func isUsed(_ name: String) -> Bool { scenes.contains { ($0["gains"]?[name]?.number ?? 0) > 0 } }
        let ribbons = isUsed("ribbons") ? gain("ribbons") : s.time.map { _ in 0 }, towers = isUsed("towers") ? gain("towers") : s.time.map { _ in 0 }
        let phrase = s.phrase(), bass = s.level(.bass)
        var wash = s.time.map { _ in 0.0 }, turn = wash
        for i in s.time.indices {
            let all = max(1e-6, ribbons[i] + towers[i]), part = ribbons[i] / all
            wash[i] = (part * (0.23 + 0.56 * bass[i] + 0.29 * s.tension[i]) + (1 - part) * (0.12 + 0.08 * bass[i])) * light
            turn[i] = phrase[i] * (0.5 + 0.5 * part)
        }
        if reduced { (wash, turn) = (calmed(wash, 0.23), calmed(turn, 0.15)) }
        build.add("velvet", tracks: ["wash": wash, "turn": turn])
        let place = room.visor, face = room.face, head: [String: [Double]] = place == nil ? [:] : ["headx": build.tracks["dance.x"]!.map(Double.init), "heady": build.tracks["dance.y"]!.map(Double.init)]
        if isUsed("ribbons") {
            let lanes = strips(s, limit: isLight ? 3 : 6), rows = ScoreInstruments.ribbons(s, lanes, reduced: reduced, turned: Double(seed % 628) / 100), few = eased(3) { $0["strips"]?.number ?? 6 }, moved = eased(1.2) { $0["shift"]?.number ?? 0 }
            for (i, row) in rows.enumerated() {
                var tracks = row.tracks.merging(head, uniquingKeysWith: { $1 })
                // The quietest instruments leave first where a scene wants fewer strips.
                tracks["gain"] = zip(ribbons, few).map { $0 * light * min(1, max(0, $1 - Double(i))) }.map { $0 < 0.002 ? 0 : $0 }
                tracks["shift"] = moved.map { 2 * (room.strips - 0.624 + $0) }
                var values = ["tint": Double((i + seed / 628) % 6), "face": place == nil ? 0 : 1, "faceW": face.width, "faceH": face.height, "quietTop": 2, "quietEnd": 3]
                if let place { values["faceX"] = place[0]; values["faceY"] = place[1] }
                if let lyrics = room.lyrics { values["quietTop"] = lyrics.top - 0.055; values["quietEnd"] = lyrics.bottom > 0.8 ? 2 : lyrics.bottom - 0.02 }
                build.add("ribbons", values, tracks: tracks, events: row.events)
            }
        }
        guard isUsed("towers") else { return [] }
        var heard: [String] = []
        let grow = eased(2) { $0["grow"]?.number ?? 1 }
        for (i, wanted) in (performance["banks"]?.listValue?.compactMap(\.string) ?? ["master", "master"]).prefix(2).enumerated() {
            let (name, sources) = ScoreInstruments.sources(wanted, evidence), heights = try memory.heights(name) { try ScoreInstruments.heights(s, sources, ffmpeg: ffmpeg) }
            heard.append(name)
            var tracks = ScoreInstruments.bank(s, heights, isRight: i == 1, reduced: reduced)
            tracks["gain"] = towers.map { $0 * light }.map { $0 < 0.002 ? 0 : $0 }
            tracks["grow"] = grow
            build.add("towers", ["side": Double(i)], tracks: tracks)
        }
        return heard
    }

    /// The song's instruments. Where stems name fewer than three, the low and the high end of the whole mix join them:
    /// they are parts of the sound and claim to be no instrument.
    private static func strips(_ s: ScoreSignals, limit: Int) -> [ScoreSignals.Lane] {
        let own = ScoreInstruments.cast(s, limit: limit)
        guard s.lanes.count < 3 else { return own }
        let master = s.evidence.master.values
        let bands = [("mix.low", ["sub", "bass"]), ("mix.high", ["highMid"])].compactMap { id, names -> ScoreSignals.Lane? in
            let parts = names.compactMap { master[$0] }
            guard let first = parts.first else { return nil }
            let level = first.indices.map { i in parts.reduce(0) { $0 + $1[i] * $1[i] }.squareRoot() }, usual = percentile(level, 95)
            guard usual > 1e-7 else { return nil }
            return .init(id: id, role: "mix", share: 0.6, activity: N.follow(interpolate(s.time, s.evidence.clock, level).map { min(1, $0 / usual) * 0.6 }, 0.07, 0.35))
        }
        return Array((own + bands).prefix(limit))
    }

    private static func calmed(_ values: [Double], _ factor: Double) -> [Double] { let middle = mean(values); return N.blur(values, 19).map { factor * $0 + (1 - factor) * middle } }

    // MARK: Over an artwork

    private static func picture(_ build: inout Builder, _ s: ScoreSignals, _ performance: PyDict, _ art: StageArtwork, _ reduced: Bool, _ isLight: Bool, _ light: Double, _ eased: Easing) {
        let mode = performance.text("subjects", "independent"), move = performance.number("move", 1), busy = performance.number("busy", 0), lead = s.sung, backing = s.level(.backing), chords = s.level(.chords), pads = s.level(.pads), bass = s.level(.bass)
        let isNight = art.brightness < 0.42, dusk = N.smoothstep(0.62, 0.30, art.brightness)
        // The subjects breathe on their own ground: each with a voice of its own, or both with the bass.
        var body: [String: [Double]] = [:]
        let drive = N.follow(bass, 0.045, 0.36), sources = mode == "independent" ? [lead, backing] : [drive, drive]
        for i in 0..<2 {
            let pivot = i < art.pivots.count ? art.pivots[i] : (0.5, 0.65), isFree = i < art.pivots.count && ["independent", "collective"].contains(mode) && !reduced
            let amount = N.spring(zip(sources[i], drive).map { $0 * (0.42 + 0.58 * $1) }, 5 + Double(i)).map { isFree ? $0 * min(2.1, move * (1 + 0.35 * busy)) : 0 }
            body["x\(i)"] = [pivot.0]; body["y\(i)"] = [pivot.1]
            body["bounce\(i)"] = amount.map { 0.0052 * $0 }; body["lean\(i)"] = amount.map { (i == 0 ? 0.014 : -0.014) * $0 }
            body["zoom\(i)"] = amount.map { 0.023 * $0 }; body["elastic\(i)"] = amount.map { 0.061 * $0 }
        }
        build.add("illustration", tracks: body)
        guard mode != "still" else { return }

        let key = art.lamps.first, fill = art.lamps.count > 1 ? art.lamps[1] : nil, sky = art.sky, hasSparks = performance.flag("sparks") && sky != nil && !reduced
        let places = sky ?? (0.30, 0.76, 0.30), skies = eased(3) { $0["sky"]?.number ?? 0.8 }
        func at(_ time: Double) -> Int { min(s.time.count - 1, max(0, pyRoundInt(time * N.rate))) }
        // A change of the arrangement lights the sky on one side, then on the other. Strong hits answer it.
        var answers: [SIMD4<Float>] = []
        if !reduced {
            for accent in s.accents {
                let much = accent.strength * skies[at(accent.time)] * (hasSparks ? 1 : 0.62)
                if accent.kind == .change {
                    answers.append(SIMD4(Float(accent.time), Float(much), 0, 0.24)); answers.append(SIMD4(Float(accent.time + 0.26), Float(much * 0.82), 1, 0.62))
                } else if hasSparks && !answers.isEmpty || busy > 0, accent.time - Double(answers.last?.x ?? -9) > 1.24, accent.strength > 0.46 - 0.12 * busy, s.fullness[at(accent.time)] > 0.68 - 0.13 * busy {
                    let last = answers.last ?? SIMD4(0, 0, 1, 0)
                    answers.append(SIMD4(Float(accent.time), Float(hasSparks ? much : much * (0.55 + 0.45 * busy)), 1 - last.z, 0.11 * Float(answers.count % 9)))
                }
            }
            answers.sort { $0.x < $1.x }
        }
        // A rising sound before a change climbs from the ground as a spark.
        var fuse = s.time.map { _ in 0.0 }, climb = fuse
        if hasSparks {
            for start in s.sounds {
                guard s.accents.contains(where: { $0.kind == .change && $0.time - start > 1.3 && $0.time - start < 5 }) else { continue }
                for i in at(start)..<min(s.time.count, at(start) + Int(2.4 * N.rate)) {
                    let since = s.time[i] - start, gate = N.smoothstep(0, 0.27, since) * (1 - N.smoothstep(1.7, 2.4, since))
                    fuse[i] = max(fuse[i], gate)
                    if gate > 0 { climb[i] += 0.62 * N.smoothstep(0, 1.9, since) + 0.38 * N.smoothstep(-0.03, 0.63, s.pitch[i]) }
                }
            }
        }
        // Without a lamp in the picture its middle keeps a faint, steady warmth and nothing pretends to shine.
        var warm = s.time.indices.map { (0.19 + (0.44 * lead[$0] + 0.36 * chords[$0]) * (1 + 0.35 * busy)) * light }
        if busy > 0, !reduced {
            // In a lively profile the lamps answer strong hits, at most twice a second.
            var last = -9.0
            for accent in s.accents where accent.time - last >= 0.5 && accent.strength > 0.3 {
                last = accent.time
                for i in max(0, at(accent.time - 0.03))..<min(s.time.count, at(accent.time) + 60) {
                    let since = s.time[i] - accent.time
                    warm[i] += 0.62 * busy * accent.strength * light * N.smoothstep(-0.03, 0.05, since) * exp(-max(0, since - 0.05) / 0.20)
                }
            }
        }
        if reduced { warm = calmed(warm, 0.45) }
        let night = 0.05 + 0.35 * dusk, start: [String: Double] = ["fx": places.0, "fy": places.2 + 0.302 * art.tall, "span": 0.339 * art.tall]
        func size(_ lamp: StageArtwork.Lamp?, _ usual: (Double, Double)) -> (Double, Double) {
            guard let lamp else { return usual }
            let grown = min(1.5, max(0.6, max(lamp.width / 0.039, lamp.height / 0.086)))
            return (usual.0 * grown, usual.1 * grown)
        }
        let wide = size(key, (0.078, 0.173)), small = size(fill, (0.053, 0.102))
        var window: [String: Double] = ["night": night, "windowEmission": 0.63, "windowBloom": 0.51, "keyW": wide.0, "keyH": wide.1, "fillW": small.0, "fillH": small.1]
        window["x0"] = key?.x ?? 0.5; window["y0"] = key?.y ?? 0.45; window["keyGain"] = key.map { min(1, 0.45 + 0.75 * $0.strength) } ?? 0
        window["x1"] = fill?.x ?? 0.5; window["y1"] = fill?.y ?? 0.9; window["fillGain"] = fill.map { min(1, 0.4 + 0.8 * $0.strength) } ?? 0
        window.merge(start) { $1 }
        build.add("window", window,
                  tracks: ["warm": warm, "dim": s.tension.map { 0.22 * $0 * dusk }, "fuse": fuse, "climb": climb])
        if hasSparks, !isLight { build.add("fountains", ["gain": 1.38 * light, "x0": places.0, "x1": places.1, "height": places.2 + 0.086 * art.tall], events: answers) }
        if !reduced, !isLight {
            let isSnow = performance.flag("snow") && isNight, amount = s.time.indices.map { (0.19 + 0.33 * backing[$0]) * (isSnow ? 1 : 0.5) * (min(1, 0.4 + 0.6 * move) + 0.8 * busy) * light }
            // Snow falls. Anything else that floats in the light rises slowly.
            build.add("motes", isSnow ? ["size": 1.2, "share": 0.43, "behind": 0.67] : ["size": 0.8, "share": 0.3, "behind": 0.67, "tint": 0.6],
                      tracks: ["amount": amount, "fall": N.runningSum(bass.map { (isSnow ? 0.39 + $0 * 0.25 : -0.10 - $0 * 0.10) * (0.7 + 0.3 * min(1, move) + busy) / N.rate }), "wind": N.runningSum(s.level(.sounds).map { (0.24 + $0 * 0.45) / N.rate * (isSnow ? 1 : 0.4) })])
        }
        build.add("atmosphere", ["sky0": places.0, "sky1": places.1, "skyY": places.2, "flash": reduced ? 0 : light * (1 + 0.7 * busy), "motion": reduced ? 0 : 1, "ambient": 0.25 + 0.75 * dusk].merging(start) { $1 },
                  tracks: ["mist": reduced ? [0.35] : backing.map { (0.26 + 0.55 * $0) * (0.4 + 0.6 * dusk) }, "cool": reduced ? [0.23] : pads.map { 0.28 + $0 * 0.62 }, "fuse": fuse, "climb": climb], events: answers)
    }
}

extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
}
