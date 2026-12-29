import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// Opens songs that a project holds prepared (`app.studio_inputs`,
/// `app.item_settings`, `app.reopened`). Its words are never looked for again. A song
/// whose saved preparation no longer answers for it is prepared, which keeps saved timing.
/// Only what a look needs of the music and was never measured is measured now.
enum SongOpener {
    static let automationKeys = ["automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode", "lyricFree"] + Look.director + Look.performance.map(\.key)
    static let appearanceKeys = ["compositionMode", "artworkFraming", "compositionSide", "compositionFace", "lineCount", "facePlacement", "faceScale"] + Look.visor
    /// What decides the measurements preparation makes.
    static let analysisKeys = ["lyricFree", "stemMode", "acousticQuality"]
    /// A project's files that preparation starts from. Hand timing is read again on every opening.
    private static let preparedFrom = [".words.json", ".json", ".corrected.json", ".performance.json", ".written-lyrics.json"]
    static let modes = ["adaptive", "phrase", "word", "syllable", "progressive"]

    struct Project { var settings: PyDict, stems: [PyValue], direction: String?, inputs: [String: String], document: String?, checksum: String?, assets: [String: String] }
    struct Item {
        var audio: String, settings: PyDict, project: Project?
        var recognise: Bool?, lyricsText: String?, lyrics: String?, vocals: String?
        /// Stems chosen with this song, instead of those its project has or that lie beside it.
        var supplied: [PyValue] = []
        /// Files the song goes without, although they lie beside it.
        var cleared: Set<String> = []
        var stems: [PyValue] { supplied.isEmpty ? project?.stems ?? [] : supplied }
        var hasSuppliedStems: Bool { !supplied.isEmpty }
        var name: String { ((audio as NSString).lastPathComponent as NSString).deletingPathExtension }
    }

    /// Why a song has to be prepared before it can be opened.
    struct NeedsPreparing: Error { let reason: String }

    // MARK: The queue

    static func manifest(_ track: PyValue) -> URL? {
        if let named = track["project"]?.string, !named.isEmpty { return URL(fileURLWithPath: named) }
        guard let audio = track["audio"]?.string else { return nil }
        return (try? TrackDiscovery.assets(for: audio))?.project.map { URL(fileURLWithPath: $0) }
    }

    /// Whether every song in the request can be opened or prepared here just as well as by a developer's Python service.
    static func isComplete(_ request: PyValue, _ context: StudioContext, canRecognise: Bool, separation: (here: Bool, service: Bool)) -> Bool {
        guard let fields = request.dictValue, let items = try? items(request, defaults: context.defaults) else { return false }
        return items.allSatisfy { item in
            let settings = settings(item, fields, defaults: context.defaults)
            if (try? prepared(item, fields, context)) != nil { return true }
            guard settings.flag("lyricFree") || canRecognise && ["", "auto", "mlx-parakeet", "onnx-parakeet"].contains(settings.text("engine")) else { return false }
            guard separation.service else { return true }
            if SongPreparer.followsMusic(settings), settings.text("stemMode") == "multi-stem" { return false }
            if SongPreparer.followsMusic(settings), settings.text("stemMode") == "two-stem" { return separation.here }
            // The quick choice is Demucs.
            if separation.here, settings.text("separationQuality", "fast") != "fast" { return true }
            return settings.flag("lyricFree") || !settings.flag("separateVocals") || item.vocals != nil || TrackDiscovery.resolve(item.audio).vocals != nil
                || SongPreparer.separatedVoice(item.audio, settings, cache: context.cache) != nil
        }
    }

    static func items(_ request: PyValue, defaults: PyDict) throws -> [Item] {
        typealias Failure = PreparedState.Unsupported
        guard let requested = request["tracks"]?.listValue, !requested.isEmpty else { throw Failure("Choose at least one audio file.") }
        var items: [Item] = []
        for entry in requested {
            guard entry.dictValue != nil else { throw Failure("Each song requires its own file selection.") }
            var given = entry.dictValue!, project: Project?
            if let manifest = manifest(entry) {
                let opened = try ProjectManifest.openTrack(manifest), rows = opened.document["assets"]!.fields!
                let restored = try PyValue(opened.settings).dictValue!
                var paths: [String: String] = [:]
                for (key, row) in rows { paths[key] = try ProjectManifest.location(manifest, row, mode: opened.document["mode"]!.text!) }
                let prepared = rows.first { $0.0 == PreparedSong.asset }?.1
                project = Project(settings: PyDict(restored.keys.filter { defaults.contains($0) || PreparedState.settingKeys.contains($0) }.map { ($0, restored[$0]!) }),
                                  stems: try opened.stems.map { try PyValue($0) }, direction: opened.assets["direction"],
                                  inputs: Dictionary(uniqueKeysWithValues: rows.compactMap { key, row in row["sha256"]?.text.map { (key, $0) } }),
                                  document: prepared == nil ? nil : paths[PreparedSong.asset], checksum: prepared?["sha256"]?.text, assets: paths)
                var merged = PyDict([("face", .bool(restored.flag("face")))])
                for key in opened.assets.keys { merged[key] = .str(opened.assets[key]!) }
                for key in given.keys where !given[key]!.isNone { merged[key] = given[key]! }
                for key in given["cleared"]?.listValue ?? [] { if let key = key.string, given[key]?.truthy != true { merged[key] = PyValue.none } }
                merged["audio"] = .str(opened.assets["master"]!)
                given = merged
            }
            guard let named = given["audio"]?.string, TrackDiscovery.isFile(named) else { throw Failure("An audio file from the queue is no longer available.") }
            let audio = ProjectManifest.realPath(named)
            guard TrackDiscovery.audioExtensions.contains(where: audio.lowercased().hasSuffix), !items.contains(where: { $0.audio == audio }) else {
                throw Failure("Select each supported audio file once.")
            }
            var item = Item(audio: audio, settings: PyDict([("face", .bool(given.flag("face")))]), project: project)
            if case .bool(let recognise)? = request["recognise"] { item.recognise = recognise }
            item.cleared = Set((given["cleared"]?.listValue ?? []).compactMap(\.string)).intersection(["cover", "lyrics", "vocals"])
            item.supplied = try (given["stems"]?.listValue ?? []).prefix(32).map { row in
                guard let path = row["path"]?.string, TrackDiscovery.isFile(path) else { throw Failure("A stem of \((audio as NSString).lastPathComponent) is no longer available.") }
                let known = project?.stems.first { $0["id"] == row["id"] && $0["path"]?.string.map(ProjectManifest.realPath) == ProjectManifest.realPath(path) }
                return .dict(PyDict([("id", row["id"] ?? .none), ("role", row["role"] ?? .none), ("path", .str(ProjectManifest.realPath(path))), ("origin", known?["origin"] ?? "supplied"),
                                     ("offsetUs", .int(row["offsetUs"]?.number.map { Int($0) } ?? 0)), ("checked", row["checked"] ?? false),
                                     ("sha256", .str(try FileIdentity.sha256(of: URL(fileURLWithPath: path))))]))
            }
            if let text = given["lyricsText"], !text.isNone {
                guard let text = text.string, text.unicodeScalars.count <= 16000 else { throw Failure("Paste up to 16,000 characters of written lyrics.") }
                item.lyricsText = text.stripped
            }
            for (field, title, extensions) in [("lyrics", "Lyrics", TrackDiscovery.lyricExtensions), ("cover", "Cover", TrackDiscovery.imageExtensions),
                                               ("vocals", "Vocals", TrackDiscovery.audioExtensions)] {
                guard let value = given[field], value.truthy else { continue }
                guard let file = value.string, extensions.contains(where: file.lowercased().hasSuffix), TrackDiscovery.isFile(file) else {
                    throw Failure("\(title) is unavailable for \((audio as NSString).lastPathComponent).")
                }
                switch field {
                case "cover": item.settings["cover"] = .str(file)
                case "lyrics": item.lyrics = file
                default: item.vocals = file
                }
            }
            items.append(item)
        }
        return items
    }

    /// The queue's settings, then the project's, then the song's own.
    static func settings(_ item: Item, _ request: PyDict, defaults: PyDict) -> PyDict {
        let override = request["visualOverride"] == .bool(true)
        var settings = defaults
        for key in PreparedState.settingKeys { settings[key] = request[key] ?? defaults[key] ?? PyValue.none }
        settings["cover"] = request["cover"] ?? PyValue.none
        let project = override ? nil : item.project?.settings
        if let project { settings.update(project) }
        if !override { settings.update(savedLook(item.audio)) }
        settings.update(item.settings)
        Look.normalise(&settings, defaults: defaults)
        if let project, !project.isEmpty {
            // Older projects keep their framing until someone changes it.
            if !project.contains("compositionMode") { settings["compositionMode"] = "legacy" }
            // They were saved with lines, whatever the song on screen before them uses.
            if !project.contains("lyricDisplay") { settings["lyricDisplay"] = "lines" }
            if project.flag("director") {
                for key in Look.director { if let value = project[key] { settings[key] = value } }
                settings["directorGeneration"] = project["directorGeneration"] ?? "classic"
            }
        }
        if let recognise = item.recognise { settings["lyricFree"] = .bool(!recognise) }
        return settings
    }

    private static func savedLook(_ audio: String) -> PyDict {
        let saved = readTable(PythonPath.replacingSuffix(audio, with: ".visual.json"))
        guard let settings = saved["settings"]?.dictValue, saved["version"] == 1, let master = saved["masterSHA256"]?.string,
              master == (try? FileIdentity.sha256(of: URL(fileURLWithPath: audio))) else { return PyDict() }
        return PyDict(settings.keys.filter(automationKeys.contains).map { ($0, settings[$0]!) })
    }

    // MARK: Opening

    /// The preparation a project was saved with, when it still answers for the song and the request.
    static func prepared(_ item: Item, _ request: PyDict, _ context: StudioContext) throws -> (song: PreparedState, settings: PyDict, project: Project) {
        func again(_ reason: String) -> NeedsPreparing { NeedsPreparing(reason: reason) }
        guard let project = item.project, let document = project.document else { throw again("This song has not been prepared in a saved project.") }
        guard request["reuseJson"] != .bool(false) else { throw again("Recognising this song again was asked for.") }
        let audio = item.audio, wanted = project.assets
        let settings = settings(item, request, defaults: context.defaults)
        for (key, title, path) in [("cover", "artwork", settings["cover"]?.string), ("lyrics", "lyric sheet", item.lyrics), ("vocals", "vocal stem", item.vocals)] {
            guard let path, !path.isEmpty else { continue }
            guard let saved = wanted[key], ProjectManifest.realPath(path) == ProjectManifest.realPath(saved) else { throw again("Another \(title) was chosen than this project was prepared with.") }
        }
        for (key, title) in [("cover", "artwork"), ("lyrics", "lyric sheet"), ("vocals", "vocal stem")] where item.cleared.contains(key) && wanted[key] != nil {
            throw again("This project was prepared with \(key == "cover" ? title : "a " + title).")
        }
        if item.hasSuppliedStems {
            func content(_ stems: [PyValue]) -> Set<String> { Set(stems.map { "\($0["role"]?.string ?? "") \($0["offsetUs"]?.integer ?? 0) \($0["sha256"]?.string ?? "")" }) }
            guard content(item.supplied).isSubset(of: content(project.stems)) else { throw again("Other stems were chosen than this project was prepared with.") }
        }
        for suffix in preparedFrom {
            let path = wanted["timing" + suffix] ?? PythonPath.replacingSuffix(audio, with: suffix)
            let sum = TrackDiscovery.isFile(path) ? try FileIdentity.sha256(of: URL(fileURLWithPath: path)) : nil
            guard sum == project.inputs["timing" + suffix] else { throw again("The words this project was prepared from have changed.") }
        }
        if let typed = item.lyricsText {
            let written = readTable(PythonPath.replacingSuffix(audio, with: ".written-lyrics.json"))["text"]?.string ?? ""
            guard same(written.stripped, typed) else { throw again("The written lyrics have changed since this project was prepared.") }
        }
        let song: PreparedState
        do { song = try PreparedState(document, assets: wanted, settings: settings, song: audio, checksum: project.checksum) }
        catch let problem as PreparedState.Unsupported { throw again(problem.localizedDescription) }
        let before = song.sections["analysis"]!
        guard analysisKeys.allSatisfy({ (settings[$0] ?? PyValue.none) == (before[$0] ?? PyValue.none) }) else { throw again("What to analyse has changed since this project was prepared.") }
        if request["experimentalAcousticPilot"] == .bool(true), context.pilotAvailable, song.section("acoustic", "pilot").map({ $0["method"]?.string == WordSoundsRun.method }) ?? true, !settings.flag("lyricFree") {
            throw again("This project was prepared without the acoustic pilot.")
        }
        if request["experimentalWordSounds"] == .bool(true), context.wordSoundsAvailable, song.section("acoustic", "pilot")?["method"]?.string != WordSoundsRun.method, !settings.flag("lyricFree") {
            throw again("This project was prepared without experimental sound timing.")
        }
        return (song, settings, project)
    }

    static func open(_ item: Item, _ request: PyDict, _ context: StudioContext, folder: String) throws -> OpenSong {
        let audio = item.audio, found = try prepared(item, request, context), song = found.song, project = found.project
        if let written = writtenLines(audio, song.section("media", "lyrics")?.string) { try song.restore(written: written) }
        var settings = found.settings
        song.outputFolder = settings["outputDir"]?.ifTruthy?.string ?? (audio as NSString).deletingLastPathComponent
        let preferences = readTable(PythonPath.replacingSuffix(audio, with: ".karaoke.json"))
        if let mode = preferences["presentation"]?.string, modes.contains(mode), let sum = preferences["audioSHA256"]?.string, sum == song.identity() { settings["karaokePresentation"] = .str(mode) }
        song.settings = settings
        if song.hasNeutralCover { song.cover = try neutralArtwork(folder) }
        let composer = Composer(song, context)
        composer.saved = project.direction
        composer.stems = project.stems
        // A look that follows the music may be newer than what was measured.
        if settings.text("automationPreset", "off") != "off" || settings.flag("automationRoutes") || settings["director"] == .bool(true) { try composer.measuredMusic() }
        if settings["director"] == .bool(true) { try composer.musicStructure() }

        let samples = try SongAudio.samples(audio, ffmpeg: context.ffmpeg), mix = folder + "/mix.wav"
        try SongAudio.write(samples, to: mix)
        let opened = OpenSong(song: song, composer: composer, folder: folder, mix: mix, stems: project.stems)
        try opened.fitArtwork()
        var voice: [Int16]?
        if song.section("music", "voiceWave") != nil, let stem = song.companions["vocals"]?.string, let heard = try? SongAudio.samples(stem, ffmpeg: context.ffmpeg) {
            voice = heard
            song.voiceFile = folder + "/vocals.wav"
            try SongAudio.write(heard, to: song.voiceFile!)
        }
        // A waveform or party effect chosen after preparation needs more of the sound than was measured for it.
        let known = song.analysis, spectrum = settings.text("waveform", "off") != "off", party = settings.text("visualMode") == "party", bpm = tempo(settings)
        let bands = known?["bands"].map { $0["$array"] != nil || $0.truthy } ?? false, motion = known?["motion"].map { !$0.isNone } ?? false
        if known == nil || spectrum != bands || bpm != nil || party != motion {
            song.measured = SoundAnalysis.measure(samples, voice: voice, spectrum: spectrum, party: party, bpm: bpm)
        }
        return opened
    }

    /// Opens what the preparer wrote. Everything it found is in the document and its evidence.
    static func open(_ prepared: SongPreparer.Prepared, _ item: Item, _ context: StudioContext, folder: String) throws -> OpenSong {
        let song = try PreparedState(prepared.document)
        song.outputFolder = song.section("media", "outputFolder")?.string
        song.voiceFile = song.section("media", "voicePreview")?.string
        if let evidence = prepared.evidence { song.keep(evidence) }
        let composer = Composer(song, context), stems = item.stems
        composer.saved = item.project?.direction
        composer.stems = stems.isEmpty ? nil : stems
        let opened = OpenSong(song: song, composer: composer, folder: folder, mix: prepared.mix, stems: stems)
        try opened.fitArtwork()
        // The scenes, so the first preview has nothing left to decide.
        let settings = song.settings
        if settings.flag("director") || !song.hasNeutralCover && settings.text("compositionMode", "legacy") != "legacy" {
            do { _ = try composer.direct(song.published()) }
            catch let missing as NotYetNative { composer.notes.append(missing.localizedDescription) }        // The words can still be reviewed.
        }
        return opened
    }

    /// The lyrics a project was prepared with: pasted ones, else its own file.
    private static func writtenLines(_ audio: String, _ lyrics: String?) -> [String]? {
        let pasted = readTable(PythonPath.replacingSuffix(audio, with: ".written-lyrics.json"))["text"]?.string ?? ""
        let lines = !pasted.stripped.isEmpty ? LyricSheet.lines(pasted) : lyrics.flatMap { try? LyricSheet.track($0).lines }
        return lines.map(LyricSheet.cleaned)
    }

    static func tempo(_ settings: PyDict) -> Double? {
        let bpm = settings["bpm"].flatMap { $0.number ?? $0.string.flatMap { Double($0.stripped) } } ?? 0
        return bpm > 0 ? pyMax(40, pyMin(bpm, 240)) : nil
    }

    static func neutralArtwork(_ folder: String, black: Bool = false) throws -> String {
        let path = folder + (black ? "/black.ppm" : "/neutral.ppm"), colour: [UInt8] = black ? [0, 0, 0] : [17, 22, 36]
        try (Data("P6\n16 16\n255\n".utf8) + Data((0..<256).flatMap { _ in colour })).write(to: URL(fileURLWithPath: path))
        return path
    }
}

/// A prepared song that is open for editing.
final class OpenSong {
    let song: PreparedState, composer: Composer
    let folder: String, mix: String, stems: [PyValue]
    private(set) var artwork = ""
    var preview: String?, clip: String?

    init(song: PreparedState, composer: Composer, folder: String, mix: String, stems: [PyValue]) {
        (self.song, self.composer, self.folder, self.mix, self.stems) = (song, composer, folder, mix, stems)
    }

    /// The artwork at the output's size, for the studio to show.
    func fitArtwork() throws {
        let place = folder + "/art-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        artwork = try composer.fitted(song.cover, VideoFormat.named(song.settings.text("format")), place)
    }

    /// `app.studio_track` with the curves the timeline draws.
    func track(word: Int? = nil, visuals: Bool = false) throws -> PyValue {
        guard visuals, var answer = try song.track(word: word).dictValue else { return try song.track(word: word) }
        let analysis = song.analysis.map(song.expanded), strength = analysis?["strength"]?.listValue ?? []
        answer["visuals"] = .dict(PyDict([
            ("wave", analysis?["waveform"] ?? []), ("waveRate", .int(SoundAnalysis.waveRate)), ("bands", analysis?["bands"] ?? []), ("bandRate", .int(SoundAnalysis.bandRate)),
            ("frequencies", .list(Equaliser.frequencies.map(PyValue.int))), ("vocalBands", analysis?["vocals"] ?? .none),
            ("energy", .list(stride(from: 0, to: strength.count, by: 4).map { .int(pyRoundInt((strength[$0].listValue?.last?.number ?? 0) * 100)) })),
            ("energyRate", .int(SoundAnalysis.bandRate)), ("beats", analysis?["beats"] ?? []), ("vocalWave", song.section("music", "voiceWave").map(song.expanded) ?? .none),
        ]))
        return .dict(answer)
    }

    /// The stems a project keeps: those that were measured, else those it had or that lie beside the song, and the voice.
    func projectStems(ffprobe: String?) throws -> [PyValue] {
        let measured = song.section("music", "evidence")?["sources"]?.listValue ?? []
        var rows = !measured.isEmpty ? measured : !stems.isEmpty ? stems
            : try StemSources(song.audio, mode: "automatic", ffprobe: ffprobe, vocal: nil).tracks.map { .dict($0.row) }
        if let voice = song.companions["vocals"]?.string, !rows.contains(where: { $0["id"]?.string == "isolated-vocals" }),
           !rows.contains(where: { $0["path"]?.string.map(ProjectManifest.realPath) == ProjectManifest.realPath(voice) }) {
            rows.append(.dict(PyDict([("id", "isolated-vocals"), ("role", "vocals"), ("origin", "supplied"), ("path", .str(voice)), ("offsetUs", 0)])))
        }
        return rows
    }

    /// Saves the song as a new project, exactly as it looks now.
    func save(to destination: String, packed: Bool, includeEvidence: Bool, context: StudioContext) throws -> URL {
        _ = try composer.direct(song.published())
        let document = try SongDocument.write(song, snapshot: composer.direction, stems: stems.isEmpty ? nil : stems.map { row in
            .dict(row.dictValue!.with(("path", .dict(PyDict([("$path", row["path"] ?? .none)])))))
        }, into: folder)
        func path(_ value: PyValue?) -> PyValue { value?.ifTruthy ?? .none }
        var performance = song.section("timing", "saved")?.dictValue
        if performance?["lines"]?["$same"] != nil { performance?["lines"] = song.document["timing"]?["performance"]?["lines"] ?? PyValue.none }
        let prepared = PyDict([
            ("audio", .str(song.audio)), ("lyrics", path(song.section("media", "lyrics"))), ("cover", .str(song.cover)), ("rawTranscript", path(song.section("media", "recognised"))),
            ("defaultCover", .bool(song.hasNeutralCover)), ("performance", performance.flatMap { $0.flag("lines") ? song.expanded(.dict($0)) : nil } ?? .none), ("vocals", path(song.companions["vocals"])),
        ])
        let settings = PyDict(song.settings.keys.filter { context.defaults.contains($0) || PreparedState.settingKeys.contains($0) }.map { ($0, song.settings[$0]!) })
        let rows = try projectStems(ffprobe: context.ffprobe).map { row in PyValue.dict(PyDict(["id", "role", "offsetUs", "origin", "path"].compactMap { key in row[key].map { (key, $0) } })) }
        let request = PyDict([
            ("destination", .str(destination)), ("packed", .bool(packed)), ("includeEvidence", .bool(includeEvidence)), ("settings", .dict(settings)),
            ("prepared", .dict(prepared)), ("stems", .list(rows)), ("direction", composer.direction.map { song.expanded(.dict($0)) } ?? .none), ("document", .str(document)),
        ])
        return try ProjectWriter.create(OrderedJSON.parse(PyValue.dict(request).dumped()))
    }
}
