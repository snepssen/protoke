import Foundation
import ProtokeDirector

/// `protoke song`: questions about a prepared song's document, for the command
/// line and for `scripts/song_oracle.py`. Nothing is analysed and no file changes.
public enum SongRequests {
    public static func answer(_ request: PyValue, _ context: StudioContext) -> PyValue {
        do { return .dict(PyDict([("answer", try result(request, context))])) } catch { return .dict(PyDict([("error", .str(error.localizedDescription))])) }
    }

    private static func result(_ request: PyValue, _ context: StudioContext) throws -> PyValue {
        if request["do"]?.string == "music" { return try music(request, context) }
        if request["do"]?.string == "artwork" {
            guard let path = request["path"]?.string, let cache = request["cache"]?.string, let ffmpeg = context.ffmpeg else { throw PreparedState.Unsupported("Name a picture and a folder.") }
            let begun = Date(), made = try ArtworkAnalysis.analyse(path, identity: try Composer.artworkIdentity(path), cache: cache, ffmpeg: ffmpeg, finder: request["finder"]?.string)
            return .dict(PyDict([("analysis", made), ("seconds", .float(Date().timeIntervalSince(begun)))]))
        }
        if request["do"]?.string == "draw" {
            for picture in request["pictures"]?.listValue ?? [] { try DirectorImages.draw(picture) }
            return true
        }
        if request["do"]?.string == "motion" { return try motion(request) }
        if request["do"]?.string == "score" { return try ScoreRequests.answer(request, context, raw: raw) }
        if request["do"]?.string == "words" {
            return .list((request["cases"]?.listValue ?? []).map { item in
                do { return try words(item) } catch { return .dict(PyDict([("error", .str(error.localizedDescription))])) }
            })
        }
        if request["do"]?.string == "excerpt" {
            return .str(Compatibility.excerpt(request["text"]?.string ?? "", from: request["start"]?.number ?? 0, length: request["length"]?.number ?? 0))
        }
        guard let path = request["document"]?.string else { throw PreparedState.Unsupported("Name a prepared song.") }
        let assets = request["assets"]?.dictValue.map { row in Dictionary(uniqueKeysWithValues: row.keys.compactMap { key in row[key]?.string.map { (key, $0) } }) }
        let song = try PreparedState(path, assets: assets, settings: request["settings"]?.dictValue, song: request["song"]?.string, checksum: request["checksum"]?.string)
        if let source = request["timing"]?.string { song.use(timing: source) }
        song.pilotChoice = request["pilot"]?.string
        switch request["do"]?.string {
        case "track": return try song.track(word: request["word"]?.integer)
        case "lyrics": return .str(try song.lyrics(song.presented(song.published()), plan: request["plan"]))
        case "compose":
            // Several looks one after another, as someone editing would choose them.
            guard let folder = request["folder"]?.string, let looks = request["looks"]?.listValue else { throw PreparedState.Unsupported("Name a folder and the looks.") }
            var context = context
            if let cache = request["cache"]?.string { context.cache = cache }
            let composer = Composer(song, context)
            return .list(looks.enumerated().map { index, look in
                let start = Date(), place = "\(folder)/\(index)"
                do {
                    guard let settings = look["settings"]?.dictValue else { throw PreparedState.Unsupported("A look has no settings.") }
                    try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
                    song.settings = settings
                    let made = try composer.compose(into: place, surface: look["surface"]?.truthy ?? true)
                    return .dict(PyDict([("recipe", .dict(made.recipe)), ("key", composer.direction?["key"] ?? .none), ("plan", composer.direction?["plan"] ?? .none), ("seconds", .float(Date().timeIntervalSince(start)))]))
                } catch { return .dict(PyDict([("error", .str(error.localizedDescription))])) }
            })
        case "look":
            // The rules for a look a client sends, on their own.
            return .list((request["looks"]?.listValue ?? []).map { look in
                var settings = song.settings
                Look.apply(look.dictValue ?? PyDict(), to: &settings, defaults: context.defaults)
                return .dict(settings)
            })
        default: throw PreparedState.Unsupported("Ask for the track, the lyrics, a look or a composition.")
        }
    }

    /// One step between recognised words and the words of a song.
    private static func words(_ item: PyValue) throws -> PyValue {
        func rows(_ key: String) -> [Word] { item[key]?.listValue?.compactMap(\.dictValue) ?? [] }
        func strings(_ lines: [String]) -> PyValue { .list(lines.map(PyValue.str)) }
        func sheet(_ value: LyricSheet) -> PyValue { .list([.str(value.title), strings(value.lines)]) }
        switch item["step"]?.string {
        case "track": return sheet(try LyricSheet.track(item["path"]?.string ?? ""))
        case "album": return .list(try LyricSheet.album(item["path"]?.string ?? "").map(sheet))
        case "match": return LyricSheet.match(try LyricSheet.album(item["path"]?.string ?? ""), audio: item["audio"]?.string ?? "").map(sheet) ?? .none
        case "clean": return strings(LyricSheet.cleaned(item["lines"]?.listValue?.compactMap(\.string) ?? []))
        case "align":
            let made = LyricAlignment.align(rows("heard"), to: item["lines"]?.listValue?.compactMap(\.string) ?? [])
            return .list([PerformedTiming.value(made.lines), .int(made.written), .int(made.matched)])
        case "project":
            let report = item["report"]?.dictValue ?? item["reportFile"]?.string.map { readTable($0) } ?? PyDict()
            let made = try PerformedTiming.project(report, raw: rows("raw"), baseline: rows("baseline"), duration: item["duration"] ?? 0, version: item["version"]?.integer ?? PerformedTiming.version)
            return .list([PerformedTiming.value(made.lines), .dict(made.summary)])
        default: throw PreparedState.Unsupported("Unknown step.")
        }
    }

    /// Measures a song and its stems, or takes measurements that are given, and finds its structure.
    private static func music(_ request: PyValue, _ context: StudioContext) throws -> PyValue {
        guard let folder = request["folder"]?.string else { throw PreparedState.Unsupported("Name a folder for the measurements.") }
        let begun = Date(), cache = request["cache"]?.string
        var evidence: MusicEvidence
        if let given = request["given"] {
            evidence = MusicEvidence(step: given["stepUs"]!.integer!, duration: given["durationUs"]!.integer!, sources: given["sources"]!.listValue!.map { row in
                func whole(_ key: String) -> Int { row[key]?.integer ?? 0 }
                let track = StemSources.Track(id: row["id"]!.string!, role: row["role"]!.string!, path: row["path"]?.string ?? "", sha256: "", origin: "", offset: whole("offsetUs"),
                                              duration: whole("durationUs"), rate: whole("sampleRate"), channels: 1, encodedOrigin: 0)
                let values = Dictionary(uniqueKeysWithValues: row["features"]!.listValue!.map { name in (name.string!, raw("\(folder)/\(track.id).\(name.string!).f32")) })
                return .init(track: track, measure: StemMeasure(values: values, events: []), signature: row["signature"]?.string ?? "", isReused: true)
            })
        } else {
            let found = try StemSources(request["audio"]!.string!, mode: request["mode"]?.string ?? "automatic", ffprobe: context.ffprobe, vocal: request["vocal"]?.string, declared: request["stems"]?.listValue)
            evidence = try MusicEvidence(found.tracks, quality: request["quality"]?.string ?? "standard", cache: cache, ffmpeg: context.ffmpeg)
            evidence.warnings = found.warnings
            for source in evidence.sources {
                for (name, values) in source.measure.values.merging(["pitchMovement": source.measure.pitchMovement.map(Float.init)], uniquingKeysWith: { $1 }) {
                    try values.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: "\(folder)/\(source.track.id).\(name).f32"))
                }
            }
        }
        let measured = Date().timeIntervalSince(begun)
        var structure = PyValue.none
        if let pcm = request["pcm"]?.string { structure = MusicStructure.build(evidence, timeline: request["timeline"]?.string.map { .dict(readTable($0)) }, pcm: raw(pcm)) }
        else if request["given"] != nil { structure = MusicStructure.build(evidence, timeline: request["timeline"]?.string.map { .dict(readTable($0)) }, pcm: nil) }
        else { structure = try MusicStructure.analyse(evidence, timeline: request["timeline"]?.string, cache: cache, ffmpeg: context.ffmpeg) }
        return .dict(PyDict([("evidence", .dict(evidence.section { _ in .none })), ("structure", structure), ("measured", .float(measured)), ("seconds", .float(Date().timeIntervalSince(begun)))]))
    }

    private static func raw(_ path: String) -> [Float] {
        let data = FileManager.default.contents(atPath: path) ?? Data()
        return data.withUnsafeBytes { raw in (0..<raw.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
    }

    /// What FFmpeg would be told for a kind of motion, and the map of it.
    private static func motion(_ request: PyValue) throws -> PyValue {
        guard let settings = request["settings"]?.dictValue, let path = request["path"]?.string, let width = request["width"]?.integer, let height = request["height"]?.integer else {
            throw PreparedState.Unsupported("Name the settings, a file and the size.")
        }
        let strength = (request["strength"]?.listValue ?? []).map { (time: $0.listValue![0].number!, level: $0.listValue![1].number!) }
        let beats = (request["beats"]?.listValue ?? []).compactMap(\.number), controls = settings["motionControls"]?.dictValue, extreme = settings.flag("extremeMode")
        let plan = PartyMotion(strength: strength.map { ($0.time, $0.level) }, beats: beats)
            .select(settings.text("partyEffect", "shuffle"), seed: UInt64(request["seed"]?.integer ?? 0), enabled: controls.map { $0["enabled"]?.listValue?.compactMap(\.string) ?? [] },
                    speed: controls?.number("frameSpeed", 1) ?? 1)
        let origin = request["origin"]?.number ?? 0, duration = request["duration"]?.number ?? 0
        let map = try plan.writeMap(path, width, height, duration: duration, origin: origin, extreme: extreme, strength: controls?.number("frameStrength", 1) ?? 1, check: {})
        let graph = Compatibility.graph(width, height, settings, lyrics: "/a, b/it's [1]; 2:3.ass", face: request["face"]?.string, equaliser: request["equaliser"]?.string, party: "/tmp/party.cmd", motion: map)
        return .dict(PyDict([("commands", .str(Compatibility.commands(strength, beats, extreme: extreme, offset: request["offset"]?.integer ?? 0, controls))),
                             ("used", .list(plan.used(from: origin, duration).map(PyValue.str))), ("beats", .list(plan.beats.map(PyValue.float))),
                             ("filters", .str(graph.filters)), ("audio", .str(graph.audio))]))
    }
}
