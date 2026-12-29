import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// Something only the Python service can still do.
public struct NotYetNative: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// Builds what both renderers draw: composition recipe v1 with its lyric, face
/// and equaliser tracks (`app.studio_gpu_preview`, `app.direction_for`,
/// `render_composition.py`). Preview and export call the same function.
///
/// Every part is kept until something it depends on changes, so a font, a
/// colour or a place never plans scenes or moves a mouth again.
public final class Composer {
    let song: PreparedState
    public var context: StudioContext
    let face = FaceTrack()
    private var evidence: Automation.Evidence??
    private var expandedStructure: PyDict?
    private var compiled: [(key: String, layers: [PyValue], signals: [PyValue])] = []
    private var snapshot: PyDict?
    /// A project's own `Direction.json`, for one saved without a document.
    var saved: String?
    private var covers: [String: String] = [:]

    public init(_ song: PreparedState, _ context: StudioContext) {
        self.song = song
        self.context = context
        snapshot = song.section("direction", "snapshot")?.dictValue
    }

    /// The scene plan in use: what a project saves as its approved direction.
    public var direction: PyDict? { snapshot }

    /// Why the artwork in use stays where it is: nothing could be found in it.
    private(set) var artworkProblem: String?
    /// A project's stems. They are not looked for again when it names them.
    var stems: [PyValue]?
    /// What was measured since the queue last asked, and what there was to say about the stems.
    var work: [String] = [], notes: [String] = []

    struct Direction { let plan, structure: PyDict, artwork: PyValue, acoustic: Bool, cache: String? }

    public struct Composition {
        public let recipe: PyDict, folder: String
    }

    private var hasArtwork: Bool { !song.hasNeutralCover && !song.cover.isEmpty }
    private var artwork: String { song.cover }

    /// Why the native renderer cannot draw this look, if it cannot.
    public var problem: String? {
        if let problem = context.rendererProblem { return problem }
        return song.duration > 0 && song.duration <= 43_200 ? nil : "The audio duration is outside the native renderer’s range."
    }

    /// Writes the tracks into a new folder and answers the recipe that names them.
    /// - surface: the renderer draws the curved visor itself. The compatibility renderer needs a flat track.
    /// - timeline: words with an unsaved change. The song's own when nil.
    public func compose(into folder: String, timeline: Timeline? = nil, surface: Bool = true, frameRate: Int = 60, audio: Bool = false) throws -> Composition {
        let settings = song.settings
        let published = try timeline ?? song.published(), shown = song.presented(published)
        let direction = try direct(published)
        func write(_ data: Data, _ name: String) throws -> String {
            let path = folder + "/" + name
            try data.write(to: URL(fileURLWithPath: path))
            return PythonPath.resolved(path)
        }
        let format = try VideoFormat.named(settings.text("format")), staged = try direction.flatMap { try stage($0, published, format) }
        let lyrics = try write(Data(song.lyrics(shown, plan: direction.map { .dict($0.plan) }).utf8), "lyrics.ass")
        var visor: String?
        if FaceTrack.isShown(settings, direction?.plan) {
            let track = try face.document(song, published, plan: direction?.plan, surface: surface, context: context, dance: staged?.dance)
            visor = try write(track, surface && FaceTrack.curved(settings) ? "visor.visor.json" : "visor.ass")
        }
        try listen()
        let analysis = MusicAnalysis(song.analysis, song)
        var equaliser: String?
        if settings.text("waveform", "off") != "off", let analysis {
            equaliser = try write(Data(Equaliser.document(analysis, format, settings, song.palette(), shown.words).utf8), "equaliser.ass")
        }
        let picture = direction == nil ? try fitted(artwork, format, folder) : artwork
        var recipe = try self.recipe(format, picture, lyrics, visor, equaliser, direction, analysis, frameRate)
        if let staged {
            recipe["version"] = 2
            recipe["stage"] = .dict(staged.recipe.with(("effects", .list(EffectChoices.apply(settings, to: staged.recipe["effects"]?.listValue ?? [])))))
        }
        try addMotion(to: &recipe, analysis)
        if FixedFocus.isOn(settings) { FixedFocus.hold(&recipe) }
        if context.renderer?.isMetal == false { try readable(&recipe, in: folder) }
        if !shown.words.isEmpty { recipe["cues"] = .list(cues(shown.words)) }
        if audio { recipe["audio"] = .str(PythonPath.resolved(song.audio)) }
        return Composition(recipe: recipe, folder: folder)
    }

    /// Measures the beat or the spectrum now where an effect chosen after preparation needs one.
    func listen() throws {
        let settings = song.settings, known = song.analysis, isDirected = settings.flag("director")
        let hasBands = known?["bands"].map { $0["$array"] != nil || $0.truthy } ?? false, hasMotion = known?["motion"].map { !$0.isNone } ?? false
        let spectrum = settings.text("waveform", "off") != "off", party = MotionStage.isNeeded(settings, isDirected: isDirected) || settings.text("visualMode") == "party" && !isDirected
        guard spectrum && !hasBands || party && !hasMotion, let samples = try? SongAudio.samples(song.audio, ffmpeg: context.ffmpeg) else { return }
        let voice = spectrum || hasBands ? song.companions["vocals"]?.string.flatMap { try? SongAudio.samples($0, ffmpeg: context.ffmpeg) } : nil
        song.measured = SoundAnalysis.measure(samples, voice: voice, spectrum: spectrum || hasBands, party: party || hasMotion, bpm: SongOpener.tempo(settings))
        work.append("Beat and spectrum")
    }

    // MARK: Stage

    private var performance: (key: String, made: PerformanceStage, path: String)?
    private let memory = ScoreMemory()
    /// The curves of *Motion & light*, for as long as what decides them is the same.
    var motion: (key: String, made: (effect: PyDict, path: String)?)?
    struct Staged { let recipe: PyDict, dance: FaceTrack.Dance? }

    /// The performance of an "e58" plan. A song keeps the score it was saved with for as long as what it was made for is the same.
    private func stage(_ direction: Direction, _ published: Timeline, _ format: VideoFormat) throws -> Staged? {
        let plan = direction.plan, settings = song.settings
        guard settings.flag("director"), let performance = plan["performance"], performance.truthy else { return nil }
        let layout = plan["layout"]?.dictValue ?? PyDict(), hasFace = FaceTrack.isShown(settings, plan)
        var band = layout["lyrics"]?.listValue?.compactMap(\.number).nonEmpty.map { (top: $0[1], bottom: $0[1] + $0[3]) }
        if band != nil, FixedFocus.isOn(settings) { band = FixedFocus.Style(settings).band(format) }
        let visor = hasFace ? layout["visor"]?.listValue?.compactMap(\.number).nonEmpty ?? [0.5, 0.39, 0.62] : nil
        let isPicture = performance["look"]?.string == "hearth"
        var artwork: StageArtwork?
        if isPicture {
            guard let ffmpeg = context.ffmpeg else { throw PreparedState.Unsupported("The artwork cannot be prepared without FFmpeg.") }
            artwork = try StageArtwork.make(direction.artwork, cover: self.artwork, layout: layout, format: format, cache: context.cache + "/director", ffmpeg: ffmpeg)
        }
        let scenes = (plan["scenes"]?.listValue ?? []).map { PyValue.list([$0["start"] ?? .none, $0["stage"] ?? .none]) }
        let key = try DirectorInputs.identity(.list([
            "score", .int(PerformanceStage.version), performance, .list(scenes), plan["seed"] ?? .none, .float(song.duration), plan["inputs"]?["keys"] ?? .none, .list((visor ?? []).map { .float(pyRound($0, 5)) }),
            band.map { .list([.float(pyRound($0.top, 5)), .float(pyRound($0.bottom, 5))]) } ?? .none, .int(format.width), .int(format.height), isPicture ? layout["artFrame"] ?? .none : .none]))
        let place = "\(context.cache)/director/scores"
        if self.performance?.key != key || !TrackDiscovery.isFile(self.performance!.path) {
            let made: PerformanceStage
            if let known = self.performance, known.key == key { made = known.made }
            else if let saved = PerformanceStage(saved: snapshot?["score"], key: key) { made = saved }
            else {
                guard let evidence = try scoreEvidence(published, direction.structure) else { throw PreparedState.Unsupported("The music of this song cannot be read.") }
                made = try PerformanceStage(plan: plan, evidence: evidence, seconds: song.duration, room: .init(visor: visor, lyrics: band, format: format, letters: artwork?.letters ?? []), artwork: artwork, ffmpeg: context.ffmpeg, memory: memory)
                snapshot?["score"] = made.saved(key)
                work.append("Performance score")
            }
            // Named after its content as well: a saved score may differ from what this version would make for the same plan.
            let data = made.score.data(), path = "\(place)/\(key.prefix(16))-\(FileIdentity.sha256(of: data).prefix(24)).json"
            if !TrackDiscovery.isFile(path) {
                try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
                try writeAtomically(data, toPath: path)
                Self.prune(place, keeping: 24)
            }
            self.performance = (key, made, path)
        }
        let made = self.performance!.made
        // One that is in use is never the oldest.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: self.performance!.path)
        return Staged(recipe: PerformanceStage.recipe(made, plan: plan, score: PythonPath.resolved(self.performance!.path), artwork: artwork, settings: settings), dance: FaceTrack.Dance(made.score, key: (self.performance!.path as NSString).lastPathComponent))
    }

    /// Scores are made again from a song in a second or two, so only the latest stay.
    static func prune(_ folder: String, keeping count: Int) {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".json") }.map { "\(folder)/\($0)" }
        guard files.count > count else { return }
        let dated = files.map { ($0, (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date) ?? .distantPast) }.sorted { $0.1 > $1.1 }
        for (path, _) in dated.dropFirst(count) { try? FileManager.default.removeItem(atPath: path) }
    }

    /// The song's measurements as a performance reads them.
    private func scoreEvidence(_ published: Timeline, _ structure: PyDict) throws -> ScoreEvidence? {
        let saved = try measuredMusic()
        guard let evidence = MusicEvidence(saved, numbers: song.numbers) else { return nil }
        let happenings = Dictionary((saved["sources"]?.listValue ?? []).map { ($0["id"]?.string ?? "", $0["events"]?.listValue ?? []) }, uniquingKeysWith: { a, _ in a })
        let sources = evidence.sources.map { source in
            ScoreEvidence.Source(id: source.track.id, role: source.track.role, path: source.track.path, offset: source.track.role == "master" ? 0 : source.track.offset, values: source.measure.values.mapValues { $0.map(Double.init) })
        }
        // Events are on the master's clock already.
        let entrances = evidence.sources.filter { $0.track.role == "effects" }.flatMap { source in
            (happenings[source.track.id] ?? []).filter { $0["kind"]?.string?.hasSuffix("entrance") == true }.compactMap { $0["time"]?.number.map { $0 / 1e6 } }
        }
        let words = published.words.filter { $0.reliable && $0["start"]?.number != nil && $0.end > $0.start }.map { (start: $0.start, end: $0.end) }
        return ScoreEvidence(step: Double(evidence.step) / 1e6, sources: sources, structure: structure, words: words, entrances: entrances)
    }

    // MARK: Recipe

    private func recipe(_ format: VideoFormat, _ cover: String, _ lyrics: String, _ visor: String?, _ equaliser: String?, _ direction: Direction?,
                        _ analysis: MusicAnalysis?, _ frameRate: Int) throws -> PyDict {
        let settings = song.settings, preset = settings.text("automationPreset", "off")
        let still = direction?.plan.flag("still") ?? false
        let driven = preset != "off" || settings.flag("automationRoutes") || settings.text("visualMode") == "party"
        var result = PyDict([("version", 1), ("width", .int(format.width)), ("height", .int(format.height)), ("duration", .int(pyRoundInt(song.duration * 1_000_000))),
                             ("frameRate", .dict(PyDict([("numerator", .int(frameRate)), ("denominator", 1)])))])
        if let direction, settings.flag("director") || still && !driven {
            let (layers, signals) = try compile(direction, cover, lyrics, visor, equaliser)
            result["seed"] = .int(direction.plan["seed"]!.integer! % 4_294_967_295)
            result["layers"] = .list(layers.suffix(64))
            if !signals.isEmpty { result["signals"] = .list(signals) }
            return result
        }
        func layer(_ kind: String, _ asset: String) -> PyDict { PyDict([("kind", .str(kind)), ("asset", .str(PythonPath.resolved(asset)))]) }
        var layers = [layer("image", cover)]
        if still, let direction {
            if let rect = direction.plan["layout"]?["artFrame"], !rect.isNone {
                let plate = direction.artwork["protection"]?["plate"]?.ifTruthy?.string ?? cover
                layers = [layer("image", plate).with(("rect", rect))]
            } else { layers = [PyDict([("kind", "solid"), ("color", [0, 0, 0, 1])])] }
        }
        for (kind, asset) in [("waveform", equaliser), ("visor", visor), ("text", lyrics)] { if let asset { layers.append(layer(kind, asset)) } }
        let active = preset != "off" && Automation.presets.contains(preset) || settings.flag("automationRoutes"), mode = settings["visualMode"]?.string
        var effect = layers[0], values = PyDict(), curves = PyDict(), signals: [PyValue] = [], routes: [String: [PyDict]] = [:], unavailable: [PyValue] = []
        if active {
            values = PyDict([("scale", 1.045), ("vignette", 0.15)])
            if ["cinematic", "winter", "vocalist"].contains(preset) { effect["ambient"] = true }
            let emission: PyValue = preset == "winter" ? 0.55 : ["cinematic", "electronic", "industrial", "instrumental"].contains(preset) ? 0.13 : 0
            layers.insert(PyDict([("kind", "particles"), ("color", [0.85, 0.91, 1, 0.32]),
                                  ("values", .dict(PyDict([("emission", emission), ("fall", preset == "winter" ? 0.48 : -0.95)])))]), at: 1)
        }
        if mode == "ambient", preset != "reduced-motion" { effect["ambient"] = true; values["saturation"] = 0.05 }
        if active, let evidence = musicalEvidence(), let step = song.section("music", "evidence")?["stepUs"] {
            let compiled = Automation.compile(evidence, step, settings)
            (signals, routes, unavailable) = (compiled.signals, compiled.routes, compiled.unavailable)
        }
        if mode == "party", !MotionStage.isNeeded(settings, isDirected: settings.flag("director")), let analysis, let controls = settings["motionControls"]?.dictValue, !controls.isEmpty {
            let (light, hue) = Equaliser.lighting(analysis, controls)
            if !light.isEmpty { curves["light"] = .list(light) }
            if !hue.isEmpty { values["hue"] = 0; values["saturation"] = .float(0.34 * controls.number("hueStrength", 0)); curves["hue"] = .list(hue) }
        }
        if !curves.isEmpty { effect["curves"] = .dict(curves) }
        let accent = Array(PreparedState.hex(settings["accent"]))
        effect["lightColor"] = .list([0, 2, 4].map { .float(Double(Int(String(accent[$0..<$0 + 2]), radix: 16)!) / 255) })
        if !values.isEmpty { effect["values"] = .dict(values) }
        layers[0] = effect
        for i in layers.indices {
            guard let rows = routes[layers[i].text("kind")], !rows.isEmpty else { continue }
            layers[i]["routes"] = .list(rows.stablySorted { $0.number("priority", 0) < $1.number("priority", 0) }.map(PyValue.dict))
        }
        result["seed"] = 17
        result["layers"] = .list(layers.map(PyValue.dict))
        if !signals.isEmpty { result["signals"] = .list(signals) }
        if active { result["automationIntensity"] = settings["automationIntensity"] ?? 1; result["automationUnavailable"] = .list(unavailable) }
        return result
    }

    /// The song's stems, measured now when preparation did not (`app.prepare_evidence`).
    @discardableResult
    func measuredMusic() throws -> PyValue {
        if let known = song.section("music", "evidence") { return known }
        let mode = song.settings.text("stemMode", "automatic")
        // A change of look uses the stems there are. Separating them belongs to preparation.
        let found = try StemSources(song.audio, mode: ["two-stem", "multi-stem"].contains(mode) ? "automatic" : mode, ffprobe: context.ffprobe,
                                    vocal: stems == nil ? song.companions["vocals"]?.string : nil, declared: stems)
        var made = try MusicEvidence(found.tracks, quality: song.settings.text("acousticQuality", "standard"), cache: context.cache + "/musical", ffmpeg: context.ffmpeg)
        made.warnings = found.warnings
        notes += found.warnings
        song.keep(made)
        work.append("Musical evidence")
        evidence = nil
        return song.section("music", "evidence")!
    }

    /// Its beats and sections, found now when preparation did not.
    @discardableResult
    func musicStructure() throws -> PyValue {
        if let known = song.section("music", "structure") { return known }
        guard let evidence = MusicEvidence(try measuredMusic(), numbers: song.numbers) else { throw PreparedState.Unsupported("The music of this song cannot be read.") }
        song.keep(structure: try MusicStructure.analyse(evidence, timeline: song.section("media", "acousticReport")?.string, cache: context.cache + "/musical", ffmpeg: context.ffmpeg))
        return song.section("music", "structure")!
    }

    func musicalEvidence() -> Automation.Evidence? {
        if let evidence { return evidence }
        let found = Automation.Evidence(song.section("music", "evidence"), numbers: song.numbers)
        evidence = .some(found)
        return found
    }

    /// The approved highlights in UTF-8 positions.
    private func cues(_ words: [PyDict]) -> [PyValue] {
        let last = pyRoundInt(song.duration * 1_000_000)
        var rows: [(start: Int, row: PyValue)] = []
        for (index, word) in words.enumerated() where word.reliable {
            let units = word["karaokeUnits"]?.ifTruthy?.listValue ?? [.dict(PyDict([("prefix", ""), ("active", word["text"]!), ("start", word["start"]!), ("end", word["end"]!)]))]
            for unit in units {
                let start = max(0, pyRoundInt(unit["start"]!.number! * 1_000_000)), end = min(last, pyRoundInt(unit["end"]!.number! * 1_000_000))
                guard start < end else { continue }
                rows.append((start, .dict(PyDict([("word", .int(index)), ("text", word["text"]!), ("start", .int(start)), ("end", .int(end)),
                                                  ("offset", .int(unit["prefix"]!.string!.utf8.count)), ("length", .int(unit["active"]!.string!.utf8.count))]))))
            }
        }
        return rows.stablySorted { $0.start < $1.start }.map(\.row)
    }

    /// Centre-cropped artwork at the output size (`app.prepare_cover`), for looks without a layout.
    func fitted(_ cover: String, _ format: VideoFormat, _ folder: String) throws -> String {
        let target = folder + "/cover-\(format.width)x\(format.height).png", key = "\(cover) \(format.width)x\(format.height)"
        if let made = covers[key], (try? FileManager.default.copyItem(atPath: made, toPath: target)) != nil { covers[key] = target; return target }
        guard let ffmpeg = context.ffmpeg else { throw PreparedState.Unsupported("The artwork cannot be prepared without FFmpeg.") }
        let size = "\(format.width):\(format.height)"
        do { try HelperProcess(URL(fileURLWithPath: ffmpeg), ["-y", "-i", cover, "-vf", "scale=\(size):force_original_aspect_ratio=increase,crop=\(size),setsar=1",
                                                                     "-frames:v", "1", target], timeout: 60).runAndWait()
        } catch { throw PreparedState.Unsupported("The artwork could not be prepared. It may be damaged or in a format FFmpeg cannot read.") }
        covers[key] = target
        return target
    }

    /// The portable renderer reads PNG and JPEG. Other artwork is given to it as a PNG of the same size.
    private func readable(_ recipe: inout PyDict, in folder: String) throws {
        var layers = recipe["layers"]?.listValue ?? []
        for i in layers.indices where layers[i]["kind"]?.string == "image" {
            guard let asset = layers[i]["asset"]?.string, let layer = layers[i].dictValue, let kind = PictureHeader(asset)?.kind, kind != .png, kind != .jpeg else { continue }
            let target = folder + "/artwork-\(i).png"
            // A picture can be replaced under the same name.
            let stamp = FileStamp(URL(fileURLWithPath: asset)), key = "\(asset)\u{0}\(stamp?.size ?? 0)\u{0}\(stamp?.modified ?? 0)"
            if let made = covers[key], (try? FileManager.default.copyItem(atPath: made, toPath: target)) != nil {} else {
                guard let ffmpeg = context.ffmpeg else { throw PreparedState.Unsupported("The artwork cannot be prepared without FFmpeg.") }
                do { try HelperProcess(URL(fileURLWithPath: ffmpeg), ["-v", "error", "-y", "-i", asset, "-frames:v", "1", target], timeout: 60).runAndWait() }
                catch { throw PreparedState.Unsupported("The artwork could not be prepared. It may be damaged or in a format FFmpeg cannot read.") }
            }
            covers[key] = target
            layers[i] = .dict(layer.with(("asset", .str(PythonPath.resolved(target)))))
        }
        recipe["layers"] = .list(layers)
    }

    // MARK: Scene plan

    /// Resolved, because compiling resolves them too: on Windows that adds a drive.
    private static let stand = ["lyrics": "/__protoke-lyrics__", "face": "/__protoke-face__", "equaliser": "/__protoke-equaliser__"].mapValues(PythonPath.resolved)

    /// Scenes compiled once for each plan. The tracks' paths are filled in afterwards.
    private func compile(_ direction: Direction, _ cover: String, _ lyrics: String?, _ face: String?, _ equaliser: String?) throws -> ([PyValue], [PyValue]) {
        let given = ["lyrics": lyrics, "face": face, "equaliser": equaliser].compactMapValues { $0 }
        let picture = cover.isEmpty ? nil : PythonPath.resolved(cover)
        let key = try DirectorInputs.identity(.list([.dict(direction.plan), .dict(direction.structure), picture.map(PyValue.str) ?? .none, direction.artwork, .bool(direction.acoustic),
                                                     .str(direction.cache ?? ""), .list(given.keys.sorted().map(PyValue.str))]))
        if !compiled.contains(where: { $0.key == key && $0.layers.allSatisfy { Self.exists($0["asset"]?.string) } }) {
            let answer = try DirectorCompiler.compile(.init(plan: direction.plan, structure: direction.structure, cover: picture, lyrics: given["lyrics"].map { _ in Self.stand["lyrics"]! },
                                                            face: given["face"].map { _ in Self.stand["face"]! }, equaliser: given["equaliser"].map { _ in Self.stand["equaliser"]! },
                                                            artwork: direction.artwork, acoustic: direction.acoustic, cache: direction.cache ?? "", duration: .float(song.duration)))
            for asset in answer.assets where !TrackDiscovery.isFile(asset["path"]!.string!) { try DirectorImages.draw(asset) }
            compiled.removeAll { $0.key == key }
            compiled = compiled.suffix(3) + [(key, answer.layers, answer.signals)]
        }
        let entry = compiled.first { $0.key == key }!
        let real = Dictionary(uniqueKeysWithValues: given.map { (Self.stand[$0.key]!, PythonPath.resolved($0.value)) })
        return (entry.layers.map { layer in
            guard let path = layer["asset"]?.string.flatMap({ real[$0] }) else { return layer }
            return .dict(layer.dictValue!.with(("asset", .str(path))))
        }, entry.signals)
    }

    private static func exists(_ path: String?) -> Bool { path.map { stand.values.contains($0) || TrackDiscovery.isFile($0) } ?? true }

    /// The picture's identity: the file, and a protection mask someone drew for it.
    static func artworkIdentity(_ path: String) throws -> PyValue {
        let mask = PythonPath.replacingSuffix(path, with: ".protect.png")
        return .list([.str(try FileIdentity.sha256(of: URL(fileURLWithPath: path))),
                      TrackDiscovery.isFile(mask) ? .str(try FileIdentity.sha256(of: URL(fileURLWithPath: mask))) : .none])
    }

    private var pictures: [String: (stamp: Date?, identity: PyValue)] = [:]

    /// `app.direction_for`: the plan for this song and look. The one in use is kept while they are the same.
    ///
    /// How lyrics are shown is not the director's concern: Fixed Focus keeps the plan that lines have, to the scene.
    /// Only an automatic face makes room for where the lyrics now stand.
    func direct(_ published: Timeline) throws -> Direction? {
        let found = try directed(published)
        guard let found, FixedFocus.isOn(song.settings), let layout = found.plan["layout"]?.dictValue, layout["visor"]?.truthy == true else { return found }
        let format = try VideoFormat.named(song.settings.text("format"))
        let placed = Director.compositionLayout(song.settings, artwork: found.artwork, hasWords: layout["lyrics"]?.truthy == true, width: Double(format.width), height: Double(format.height),
                                                hasArtwork: hasArtwork, band: FixedFocus.Style(song.settings).band(format))
        guard let before = layout["visor"]?.listValue, let after = placed["visor"]?.listValue, before.count == 3, after.count == 3 else { return found }
        let plan = found.plan.with(("layout", .dict(layout.with(("visor", .list([before[0], after[1], before[2]]))))))
        return Direction(plan: plan, structure: found.structure, artwork: found.artwork, acoustic: found.acoustic, cache: found.cache)
    }

    private func directed(_ published: Timeline) throws -> Direction? {
        let settings = song.settings, modern = settings.text("compositionMode", "legacy") != "legacy", animated = settings.flag("director")
        if !modern {
            if !animated { return nil }
        }
        let hasArt = hasArtwork
        artworkProblem = nil
        var cover: String? = hasArt ? artwork : nil
        if modern, Director.compositionMode(settings, hasArtwork: hasArt) == "protogen" { cover = nil }
        var art = PyValue.none, identity = PyValue.none
        if let cover {
            let stamp = try? FileManager.default.attributesOfItem(atPath: cover)[.modificationDate] as? Date
            if let known = pictures[cover], known.stamp == stamp { identity = known.identity } else {
                identity = try Self.artworkIdentity(cover)
                pictures[cover] = (stamp, identity)
            }
            if let saved = song.section("direction", "artwork"), saved["identity"] == identity { art = saved["analysis"] ?? .none }
            else if let known = song.artwork, known.path == cover, known.identity == identity { art = known.analysis }
            else {
                do {
                    guard let ffmpeg = context.ffmpeg else { throw PreparedState.Unsupported("FFmpeg was not found.") }
                    art = try ArtworkAnalysis.analyse(cover, identity: identity, cache: context.cache + "/artwork", ffmpeg: ffmpeg, finder: context.finder)
                    song.artwork = (cover, identity, art)
                    work.append("Artwork analysis")
                } catch { art = try Self.stationary(cover); artworkProblem = error.localizedDescription; notes.append("Artwork remains stationary. \(artworkProblem!)") }
            }
        }
        let words = song.shown(published.words) ?? published.words
        let format = try VideoFormat.named(settings.text("format"))
        if !modern, settings.text("directorGeneration") != "e26" { return try classic(words, art, identity, format, hasArtwork: hasArt) }
        let layout = modern ? Director.compositionLayout(settings, artwork: art, hasWords: !words.isEmpty, width: Double(format.width), height: Double(format.height), hasArtwork: hasArt) : nil
        if !animated { return Direction(plan: Director.staticPlan(layout!), structure: PyDict(), artwork: art, acoustic: false, cache: nil) }
        guard let master = song.identity() else { throw PreparedState.Unsupported("The song cannot be read.") }
        let seed = settings["directorSeed"]?.ifTruthy ?? .int(Int(master.prefix(8), radix: 16)! % (1 << 31))
        var signatures = PyDict((Look.director + ["format", "face", "faceStyle", "faceVisor", "faceExpression", "stemMode", "acousticQuality"]).map { ($0, settings[$0] ?? PyValue.none) })
        signatures["directorSeed"] = seed
        // Only a song of this generation is planned anew for these. Older ones keep the arrangement they have.
        let isStaged = settings.text("directorGeneration") == "e58"
        if isStaged { for (key, _) in Look.performance { signatures[key] = settings[key] ?? PyValue.none } }
        if let layout {
            signatures["composition"] = .dict(layout)
            for (key, name) in [("side", "compositionSide"), ("placement", "facePlacement"), ("scale", "faceScale")] { signatures[key] = settings[name] ?? PyValue.none }
        }
        let evidence = try measuredMusic()
        let stems = (evidence["sources"]?.listValue ?? []).map { [$0["role"]!, $0["sha256"]!, $0["offsetUs"] ?? 0] }.sorted { a, b in
            for i in 0..<2 where a[i] != b[i] { return OrderedJSON.precedes(a[i].string!, b[i].string!) }
            return a[2].number! < b[2].number!
        }
        let heard = try DirectorInputs.identity(.list(words.map { word in .list(["text", "start", "end", "manual", "timing_reliable"].map { word[$0] ?? .none }) }))
        let inputs = PyDict([("master", .str(master)), ("cover", identity), ("stems", .list(stems.map(PyValue.list))), ("words", .str(heard))])
        let key = try DirectorInputs.identity(.list([.str(DirectorInputs.snapshotSchema), .dict(inputs), .dict(signatures)]))
        if snapshot == nil, let saved = saved ?? song.section("direction", "saved")?.string { snapshot = readTable(saved, limit: 80_000_000) }
        let cache = context.cache + "/director"
        if let snapshot, Self.isValid(snapshot, key, song) {
            // A saved song keeps long lists of numbers apart. The colours of a performance are such a list.
            let plan = song.expanded(snapshot["plan"]!).dictValue!
            return Direction(plan: plan, structure: structure(snapshot["structure"]!), artwork: art, acoustic: plan.flag("acoustic"), cache: cache)
        }
        let measured = try musicStructure()
        let fresh = song.section("acoustic", "pilot")?["freshOwnership"] == .bool(true)
        let native = fresh ? readTable(song.folder + "/native-ownership.json")["analysis"]?.dictValue ?? PyDict() : PyDict()
        let old = snapshot?["plan"].map(song.expanded)?.dictValue.flatMap { $0["schema"]?.string == DirectorInputs.planSchema && $0["inputs"]?["keys"] == .dict(inputs) ? $0 : nil }
        func rows(_ pairs: [(String, String)]) -> PyDict { PyDict(pairs.map { ($0.0, settings[$0.1] ?? PyValue.none) }) }
        let controls = rows([("intensity", "directorIntensity"), ("creativity", "directorCreativity"), ("aesthetic", "directorAesthetic"), ("profile", "directorProfile"),
                             ("reducedMotion", "directorReducedMotion"), ("reducedFlashing", "directorReducedFlashing"), ("artwork", "directorArtwork"),
                             ("pitch", "directorPitch"), ("generation", "directorGeneration"), ("locks", "directorLocks")] + (isStaged ? Look.performance.compactMap { settings[$0]?.truthy == true ? ($1, $0) : nil } : [])).with(("seed", seed), ("width", .int(format.width)), ("height", .int(format.height)))
        var request = PyDict([("structure", song.expanded(measured)), ("words", .list(words.map(PyValue.dict))), ("artwork", art), ("native", .dict(native)),
                              ("identity", .dict(inputs)), ("controls", .dict(controls)), ("still", false)])
        request["character"] = .dict(rows([("enabled", "face"), ("expression", "faceExpression")]))
        request["previous"] = old.map(PyValue.dict) ?? PyValue.none
        request["composition"] = modern ? .dict(PyDict([("settings", .dict(settings)), ("hasArtwork", .bool(hasArt))])) : PyValue.none
        let answer = try DirectorRequest.run(.dict(request))
        let plan = answer["plan"]!.dictValue!
        snapshot = PyDict([("schema", .str(DirectorInputs.snapshotSchema)), ("plan", .dict(plan)), ("structure", answer["structure"]!), ("key", .str(key))])
        expandedStructure = nil
        notes.append("Creative direction: " + (answer["summary"]?.string ?? ""))
        return Direction(plan: plan, structure: answer["structure"]!.dictValue!, artwork: art, acoustic: plan.flag("acoustic"), cache: cache)
    }

    /// Scenes as projects from before E26 have them (`app.legacy_direction`). Their plan is kept in
    /// `<song>.scene.json` and used while the song, controls, seed and artwork are the same.
    private func classic(_ words: [Word], _ art: PyValue, _ identity: PyValue, _ format: VideoFormat, hasArtwork: Bool) throws -> Direction {
        let settings = song.settings, measured = try musicStructure()
        guard let master = song.identity() else { throw PreparedState.Unsupported("The song cannot be read.") }
        let seed = settings["directorSeed"]?.ifTruthy?.integer ?? Int(master.prefix(8), radix: 16)! % (1 << 31)
        let acoustic = song.section("media", "acousticReport")?.truthy ?? false, reduced = settings.flag("directorReducedMotion")
        let protection = art["protection"]
        // Artwork that could not be analysed was never described by its size.
        let analysed = ["version", "method", "source", "regions", "palette", "lightPoints", "subjectSHA256"].map { art["method"] == nil ? .none : art[$0] ?? PyValue.none }
            + [.bool(art["subject"]?.truthy ?? false), protection?["mode"] ?? .none, protection?["text"] ?? .none]
        let controls = ["directorIntensity", "directorCreativity", "directorAesthetic", "directorReducedMotion", "format"].map { settings[$0] ?? PyValue.none }
        let key = SavedPerformance.sum(.list([.int(Director.version), measured["sections"] ?? .none, measured["tempo"] ?? .none, .list(controls), .int(seed), .bool(hasArtwork), identity,
                                              .list(analysed), .bool(acoustic),
                                              .list(words.map { .list([.str(($0["text"]?.string ?? "").lowercased()), $0["start"] ?? .none, $0["end"] ?? .none]) })]))
        let path = PythonPath.replacingSuffix(song.audio, with: ".scene.json"), kept = readTable(path)
        let plan: PyDict
        if kept["version"] == .int(1), kept["masterSHA256"]?.string == master, kept["key"]?.string == key, let known = kept["plan"]?.dictValue { plan = known } else {
            plan = try Director.plan(measured.dictValue!, intensity: settings.text("directorIntensity"), creativity: settings.text("directorCreativity"),
                                     aesthetic: settings.text("directorAesthetic"), seed: seed, words: words.map(PyValue.dict), acoustic: acoustic, artwork: art, hasArtwork: hasArtwork,
                                     reducedMotion: reduced, width: .int(format.width), height: .int(format.height))
            // Without it, on media that cannot be written, the plan still drives this session.
            try? writeAtomically(PyValue.dict(PyDict([("version", 1), ("masterSHA256", .str(master)), ("key", .str(key)), ("plan", .dict(plan))])).dumped(), toPath: path)
            notes.append("Creative direction: " + Director.summary(plan))
        }
        return Direction(plan: plan, structure: structure(measured), artwork: art, acoustic: acoustic, cache: context.cache + "/director")
    }

    private func structure(_ value: PyValue) -> PyDict {
        if let expandedStructure { return expandedStructure }
        let whole = song.expanded(value).dictValue!
        expandedStructure = whole
        return whole
    }

    private static func isValid(_ data: PyDict, _ key: String, _ song: PreparedState) -> Bool {
        guard data["schema"]?.string == DirectorInputs.snapshotSchema, data["key"]?.string == key, let plan = data["plan"], plan["schema"]?.string == DirectorInputs.planSchema,
              let scenes = plan["scenes"]?.listValue, (1...512).contains(scenes.count), let channels = data["structure"]?["channels"]?.dictValue, channels.contains("energy") else { return false }
        let sizes = Set(channels.values.map { $0.listValue?.count ?? $0["shape"]?.listValue?.first?.integer ?? 0 })
        return sizes.count == 1 && (1...900_000).contains(sizes.first!) && scenes.allSatisfy { ($0["start"]?.number ?? 0) < ($0["end"]?.number ?? 0) }
    }

    private static func stationary(_ cover: String) throws -> PyValue {
        var art = PyDict([("protection", .dict(PyDict([("plate", .str(cover)), ("mode", "static")])))])
        if let (width, height) = PictureSize.read(cover) { art["source"] = .dict(PyDict([("width", .int(width)), ("height", .int(height))])) }
        return .dict(art)
    }
}
