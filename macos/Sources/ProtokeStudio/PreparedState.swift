import Foundation
import ProtokeDirector
import ProtokeProject

/// A prepared song, opened from its document (docs/prepared-song.md).
///
/// The sections stay as they were written, with long lists in `numbers(_:)`.
/// Hand timing, display choices and imported sound timing belong to files
/// beside the song and are read from there.
public final class PreparedState {
    public struct Unsupported: LocalizedError, Sendable {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
        static let damaged = Unsupported("A file of the prepared song is missing or damaged.")
        static let incomplete = Unsupported("The prepared song is incomplete.")
        static let measurements = Unsupported("The prepared song's measurements are damaged.")
    }

    static let largestDocument = 64 * 1024 * 1024, largestArrays = 1024 * 1024 * 1024

    public let folder: String
    /// Each section of the document, with file references as absolute paths.
    private(set) var sections: PyDict
    /// The document as it was read, and the files of the project it belongs to.
    private(set) var document: PyDict
    let assets: [String: String]?
    private(set) var arrays: Data
    public internal(set) var settings: PyDict
    public let audio: String
    public private(set) var drafts: [String: TimingDraft] = [:]
    public private(set) var timingSource: String?
    /// The artwork in use, and whether it is the plain background instead. Someone may replace it.
    public internal(set) var cover: String
    public internal(set) var hasNeutralCover: Bool
    /// The sound measured again, for a waveform or party effect the song was prepared without.
    var measured: PyDict?
    /// What was found in a picture chosen after preparation.
    var artwork: (path: String, identity: PyValue, analysis: PyValue)?
    private var audioIdentity: (stamp: [Int], sum: String)?

    /// - assets: the paths of a project's files by their names in the manifest. Nil for a session's own document.
    /// - settings: the project's look, which its manifest owns.
    /// - song: the project's audio, beside which hand timing is saved.
    /// - checksum: what the manifest says the document's SHA-256 is.
    public init(_ path: String, assets: [String: String]? = nil, settings given: PyDict? = nil, song: String? = nil, checksum: String? = nil) throws {
        let path = ProjectManifest.realPath(path)
        let home = (path as NSString).deletingLastPathComponent
        folder = home
        guard let size = Self.size(path) else { throw Unsupported.damaged }
        guard size <= Self.largestDocument else { throw Unsupported("The prepared song is too large.") }
        let content = try Data(contentsOf: URL(fileURLWithPath: path))
        if let checksum, FileIdentity.sha256(of: content) != checksum { throw Unsupported.damaged }
        guard let document = try? PyValue.parse(content) else { throw Unsupported("The prepared song is not valid JSON.") }
        guard document["schema"]?.string == PreparedSong.schema else { throw Unsupported("This prepared song was written by another version of Protoke.") }
        guard let files = document["files"]?.dictValue, let name = document["arrays"]?.string else { throw Unsupported.incomplete }
        var data = Data()
        for file in files.keys {
            let place = TrackDiscovery.join(home, file)
            guard let sum = files[file]?["sha256"]?.string, let bytes = files[file]?["bytes"]?.integer else { throw Unsupported.incomplete }
            guard !file.contains("/"), file != "..", file != ".", bytes <= Self.largestArrays, Self.size(place) == bytes,
                  let content = try? Data(contentsOf: URL(fileURLWithPath: place), options: Paths.isWindows ? [] : .mappedIfSafe), FileIdentity.sha256(of: content) == sum else { throw Unsupported.damaged }
            if file == name { data = content }
        }
        arrays = data
        self.document = document.dictValue!
        self.assets = assets
        var sections = PyDict()
        for key in ["song", "media", "settings", "analysis", "timing", "acoustic", "music", "direction", "stages"] {
            guard let value = document[key] else { throw Unsupported.incomplete }
            sections[key] = try Self.resolved(value, home, assets, data.count)
        }
        self.sections = sections
        guard let settings = given ?? sections["settings"]?.dictValue, let audio = song ?? sections["media"]?["master"]?.string,
              let timing = sections["timing"]?.dictValue, sections["song"]?["duration"]?.number != nil else { throw Unsupported.incomplete }
        self.settings = settings
        self.audio = audio
        cover = sections["media"]?["cover"]?.string ?? ""
        hasNeutralCover = sections["media"]?["neutralCover"]?.truthy ?? false
        for name in ["written", "performance", "observation"] {
            guard let row = timing[name], row.truthy else { continue }
            guard let edits = row["edits"]?.string, let lines = row["lines"], let duration = row["duration"], duration.number != nil else { throw Unsupported.incomplete }
            let file = song.map { PythonText.splitExtension($0).stem + edits } ?? edits
            drafts[name] = try TimingDraft(path: file, lines: lines, duration: duration, earlier: row["earlier"]?.dictValue)
        }
        timingSource = timing["source"]?.string
        if let timingSource, drafts[timingSource] == nil { throw Unsupported.incomplete }
    }

    private static func size(_ path: String) -> Int? {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue else { return nil }
        return try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int
    }

    private static func resolved(_ value: PyValue, _ folder: String, _ assets: [String: String]?, _ count: Int) throws -> PyValue {
        switch value {
        case .list(let items): return .list(try items.map { try resolved($0, folder, assets, count) })
        case .dict(let row):
            if row.contains("$array") {
                guard let start = row["$array"]?.integer, let width = widths[row["type"]?.string ?? ""], let shape = row["shape"]?.listValue?.compactMap(\.integer),
                      shape.count == row["shape"]?.listValue?.count, (1...2).contains(shape.count), start >= 0, shape.allSatisfy({ $0 >= 0 && $0 <= count }),
                      shape.reduce(1, { $0.multipliedReportingOverflow(by: $1).partialValue }) <= (count - min(start, count)) / width else { throw Unsupported.measurements }
                return value
            }
            if let name = row["$asset"] {
                guard let path = name.string.flatMap({ assets?[$0] }) else { throw Unsupported("The prepared song names a file that its project does not have.") }
                return .str(path)
            }
            if let name = row["$file"] {
                guard let name = name.string else { throw Unsupported.incomplete }
                let path = PythonPath.normalised(TrackDiscovery.join(folder, name))
                guard Paths.isInside(path, folder) else { throw Unsupported("The prepared song points outside its folder.") }
                return .str(path)
            }
            if let path = row["$path"] {
                guard assets == nil else { throw Unsupported("The prepared song points outside its project.") }
                return path
            }
            return .dict(PyDict(try row.keys.map { ($0, try resolved(row[$0]!, folder, assets, count)) }))
        default: return value
        }
    }

    private static let widths = ["f8": 8, "f4": 4, "i4": 4]

    // MARK: Values

    /// A number list, whether it is in the document or in the array file. Rows of a table follow each other.
    func numbers(_ value: PyValue?) -> [Double]? {
        guard let value else { return nil }
        if let items = value.listValue {
            return items.flatMap { $0.listValue?.compactMap(\.number) ?? $0.number.map { [$0] } ?? [] }
        }
        guard let start = value["$array"]?.integer, let type = value["type"]?.string, let shape = value["shape"]?.listValue?.compactMap(\.integer) else { return nil }
        let count = shape.reduce(1, *)
        return arrays.withUnsafeBytes { raw in
            (0..<count).map { i in
                switch type {
                case "f8": Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: start + i * 8, as: UInt64.self)))
                case "f4": Double(Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: start + i * 4, as: UInt32.self))))
                default: Double(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: start + i * 4, as: Int32.self)))
                }
            }
        }
    }

    /// The value with its long lists written out.
    func expanded(_ value: PyValue) -> PyValue {
        switch value {
        case .list(let items): return .list(items.map(expanded))
        case .dict(let row):
            guard row.contains("$array") else { return .dict(PyDict(row.keys.map { ($0, expanded(row[$0]!)) })) }
            let whole = row["type"]?.string == "i4", shape = row["shape"]!.listValue!.map { $0.integer! }
            let flat = numbers(value)!.map { whole ? PyValue.int(Int($0)) : .float($0) }
            guard shape.count == 2 else { return .list(flat) }
            return .list((0..<shape[0]).map { .list(Array(flat[$0 * shape[1]..<($0 + 1) * shape[1]])) })
        default: return value
        }
    }

    /// Adds what was measured of the music since the song was prepared, as if preparation had done it.
    func keep(_ evidence: MusicEvidence) {
        func store(_ curve: MusicEvidence.Curve) -> PyValue {
            arrays.append(Data(count: (8 - arrays.count % 8) % 8))
            let start = arrays.count, count: Int, type: String
            switch curve {
            case .single(let values): (count, type) = (values.count, "f4"); for value in values { withUnsafeBytes(of: value.bitPattern.littleEndian) { arrays.append(contentsOf: $0) } }
            case .double(let values): (count, type) = (values.count, "f8"); for value in values { withUnsafeBytes(of: value.bitPattern.littleEndian) { arrays.append(contentsOf: $0) } }
            }
            return .dict(PyDict([("$array", .int(start)), ("type", .str(type)), ("shape", [.int(count)]), ("measured", true)]))
        }
        let section = evidence.section(store)
        let named = section["sources"]!.listValue!.map { row in PyValue.dict(row.dictValue!.with(("path", .dict(PyDict([("$path", row["path"]!)]))))) }
        keep("evidence", .dict(section), .dict(section.with(("sources", .list(named)))))
    }

    func keep(structure: PyValue) { keep("structure", structure, structure) }

    private func keep(_ key: String, _ value: PyValue, _ written: PyValue) {
        sections["music"] = .dict(sections["music"]!.dictValue!.with((key, value)))
        document["music"] = .dict(document["music"]!.dictValue!.with((key, written)))
    }

    func section(_ name: String, _ key: String) -> PyValue? { sections[name]?[key].flatMap { $0.isNone ? Optional<PyValue>.none : .some($0) } }
    public var duration: Double { sections["song"]!["duration"]!.number! }
    var name: String { section("song", "name")?.string ?? "" }
    var analysis: PyValue? { measured.map(PyValue.dict) ?? section("music", "analysis") }
    var companions: PyDict { section("media", "companions")?.dictValue ?? PyDict() }
    var colourSeed: UInt64 { UInt64(abs(section("song", "colourSeed")?.integer ?? 0)) }

    /// The song's SHA-256, taken again when the file changes.
    public func identity() -> String? {
        guard let facts = try? FileManager.default.attributesOfItem(atPath: audio), let size = facts[.size] as? Int, let date = facts[.modificationDate] as? Date else { return nil }
        let stamp = [size, Int(date.timeIntervalSince1970 * 1_000_000)]
        if let audioIdentity, audioIdentity.stamp == stamp { return audioIdentity.sum }
        guard let sum = try? FileIdentity.sha256(of: URL(fileURLWithPath: audio)) else { return nil }
        audioIdentity = (stamp, sum)
        return sum
    }

    // MARK: Timing

    /// The timeline being edited: the lyrics by hand, the performance, or only what was heard.
    public var draft: TimingDraft? { drafts[timingSource ?? "written"] }

    public func use(timing source: String) {
        guard timingSource != nil else { return }
        timingSource = source == "observation" && drafts["observation"] != nil ? "observation" : "performance"
    }

    /// Gives the supplied lyrics their words back in a song prepared before they were kept. Times stay.
    func restore(written: [String]) throws {
        guard let draft = drafts["performance"], var saved = section("timing", "saved")?.dictValue else { return }
        saved["lines"] = draft.lines
        guard let restored = SavedPerformance.restored(saved, written: written, edits: draft.path) else { return }
        drafts["performance"] = try TimingDraft(path: draft.path, lines: restored["lines"]!, duration: draft.duration, earlier: restored["earlier"]?.dictValue)
        func changed(_ timing: PyValue?) -> PyValue {
            var timing = timing!.dictValue!, saved = timing["saved"]!.dictValue!
            for key in ["summary", "written", "earlier"] { saved[key] = restored[key] }
            saved["lines"] = .dict(PyDict([("$same", "performance")]))
            timing["saved"] = .dict(saved)
            timing["performance"] = .dict(timing["performance"]!.dictValue!.with(("lines", restored["lines"]!), ("earlier", restored["earlier"]!)))
            return .dict(timing)
        }
        sections["timing"] = changed(sections["timing"])
        document["timing"] = changed(document["timing"])
    }

    /// Published words: recognised or corrected timing, with real overlaps.
    public func published() throws -> Timeline {
        if let draft { return try draft.resolved() }
        guard let transcript = section("media", "transcript")?.string else { throw Unsupported.incomplete }
        return try Transcript.load(transcript)
    }

    /// Words with one highlight at a time. Nil when they already are.
    func shown(_ words: [PyDict]) -> [PyDict]? { timingSource == nil ? nil : Presentation.display(words) }

    var generated: Bool { timingSource == "performance" }
    var pilotMode: String? {
        guard let pilot = section("acoustic", "pilot"), pilot["status"]?.string == "ready" else { return nil }
        return pilotChoice ?? pilot["mode"]?.string
    }
    /// The highlighting chosen for the pilot since the song was prepared.
    public var pilotChoice: String?

    /// What is highlighted, and when (`app.project_presentation`).
    public func presented(_ published: Timeline) -> Timeline { presentation(published).timeline }

    /// `changed` is false when the published words are shown exactly as they are.
    private func presentation(_ published: Timeline) -> (timeline: Timeline, changed: Bool) {
        let visible = shown(published.words)
        var timeline = Timeline(words: visible ?? published.words, lines: published.lines)
        let mode = pilotMode
        let projection = mode == nil ? nil : Presentation.shown(section("acoustic", "projection")?.dictValue, published: published.words, displayed: visible)
        if let overlay {
            let applied = Presentation.applying(overlay, to: timeline.words, duration: duration)
            if applied != nil || !generated {
                let words = applied ?? timeline.words
                let shown = mode == "word" ? Presentation.wordOnly(words) : words
                return (Timeline(words: shown, lines: timeline.lines), visible != nil || applied != nil || shown != words)
            }
        }
        let performed = section("timing", "saved")?.truthy == true
        if performed {
            let chosen = settings["karaokePresentation"]?.ifTruthy?.string ?? "adaptive"
            timeline = Presentation.policy(timeline, mode: mode == "syllable" || mode == "sound" ? "syllable" : chosen)
        }
        guard let mode else { return (timeline, visible != nil || performed) }
        let shown = Presentation.pilot(timeline.words, projection, mode: mode)
        return (Timeline(words: shown, lines: timeline.lines), visible != nil || performed || shown != timeline.words)
    }

    var overlay: PyDict? { Presentation.overlay(for: audio, identity: identity) }

    // MARK: The studio's view of a song

    static let settingKeys = [
        "accent", "active", "inactive", "activeColors", "font", "sizeMode", "smartSize",
        "spacing", "lineCount", "lyricPosition", "lineGap",
        "lyricDisplay", "focusX", "focusY", "focusAlign", "focusWidth", "focusSize", "focusAhead", "focusCount", "focusFlow", "focusNextPlace",
        "focusNextX", "focusNextY", "focusNextSize", "focusSpacing", "focusOpacity", "focusLinger", "visualMode", "lyricPalette", "partyEffect",
        "motionControls", "extremeMode", "waveform", "effectColors", "bpm", "mwCmd", "engine",
        "face", "faceColor", "facePlacement", "faceScale", "faceGlow", "faceMotion", "faceVocals",
        "faceSound", "faceStyle", "faceColumns", "faceBlink", "faceDials", "separateVocals", "separationQuality",
        "keepVocalStem", "faceExpression", "reuseJson", "outputDir", "lyricsFile", "format", "karaokePresentation",
        "renderer", "automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode", "lyricFree",
        "director", "directorIntensity", "directorCreativity", "directorAesthetic", "directorSeed", "directorReducedMotion", "directorGeneration",
        "directorProfile", "directorPitch", "directorArtwork", "directorReducedFlashing", "directorLocks",
        "directorLook", "directorDance", "directorSubjects", "directorBankLeft", "directorBankRight", "directorBarHeight", "directorBarBaseline", "directorBarReach",
        "directorMotion", "directorAbsurdity", "directorEffects", "faceVisor", "visorPerformance",
        "visorSeed", "visorControls", "compositionMode", "artworkFraming", "compositionSide", "compositionFace",
    ]

    /// `app.studio_track`: everything the Sync and Studio views show.
    public func track(word: Int? = nil) throws -> PyValue {
        let source = try published(), (shown, changed) = presentation(source), overlay = overlay
        let format = try VideoFormat.named(settings["format"]?.string ?? "")
        let layout = layout(shown, format)
        var evidence = PyValue.none
        if let shared = section("acoustic", "shared"), let rate = shared["timeline"]?["sampleRate"], let factor = rate.number {
            evidence = .dict(PyDict([
                ("schema", .str(Self.evidenceSchema)), ("rate", rate), ("sources", expanded(shared["sources"] ?? .none)),
                ("events", .int(shared["timeline"]?["events"]?.listValue?.count ?? 0)),
                ("occurrences", .list(source.words.enumerated().map { Self.occurrence($1, factor, $0) })),
            ]))
        }
        let saved = section("timing", "saved")
        let chosen = settings["karaokePresentation"]?.ifTruthy
        let pilot = section("acoustic", "pilot")?.dictValue.map { row in pilotChoice.map { row.with(("mode", .str($0))) } ?? row }
        let voice = companions["vocals"] ?? .none
        return .dict(PyDict([
            ("evidence", evidence), ("words", .list(shown.words.map(PyValue.dict))),
            ("sourceWords", !changed ? .none : .list(source.words.map(PyValue.dict))),
            ("acousticPilot", pilot.map(PyValue.dict) ?? .none),
            ("karaokeMode", overlay != nil && !generated ? overlay!["mode"]! : chosen ?? (saved?.truthy == true ? "adaptive" : "word")),
            ("analysisReport", saved?["report"] ?? .none), ("rawTranscript", section("media", "recognised") ?? .none),
            ("generatedTimeline", .bool(generated)), ("canCompareSource", .bool(drafts["observation"] != nil)),
            ("timingSource", timingSource.map(PyValue.str) ?? .none),
            ("lines", .list(layout.lines.map { .list($0.map(PyValue.int)) })),
            ("lyricWindows", .list(Self.windows(shown.words))), ("equaliserColours", .list(palette().map(PyValue.str))),
            ("focus", try draft?.focus(word) ?? .none), ("pendingWord", draft?.pending.map(PyValue.int) ?? .none), ("canEditWords", .bool(draft != nil)),
            ("summary", .dict(summary())), ("vocalPreview", .bool(voicePreview != nil)), ("vocalSource", voice),
            ("activeSize", .int(layout.activeSize)), ("inactiveSize", .int(layout.inactiveSize)), ("gap", .int(layout.gap)),
            ("baseline", .int(LyricLayout.baseline(format, activeSize: layout.activeSize, waveform: settings["waveform"]?.string ?? ""))),
            ("settings", .dict(PyDict(Self.settingKeys.map { ($0, settings[$0] ?? .none) }))),
        ]))
    }

    /// The voice alone, decoded for listening.
    public var voicePreview: String? { voiceFile ?? section("media", "voicePreview")?.string }
    public var voiceFile: String?
    static let evidenceSchema = "protoke.evidence/1"

    func layout(_ timeline: Timeline, _ format: VideoFormat, region: Region? = nil, karaoke: Bool = false) -> LyricLayout {
        LyricLayout.make(timeline, sizeMode: settings["sizeMode"]?.string ?? "default", spacing: settings["spacing"]?.string ?? "tight",
                         smart: settings["smartSize"]?.truthy ?? false, gapBreak: settings["lineGap"]?.number ?? 1.2, format: format, region: region, karaoke: karaoke)
    }

    private static func occurrence(_ word: PyDict, _ rate: Double, _ index: Int) -> PyValue {
        let status = (word["timingStatus"] ?? word["status"])?.string
        let manual = word.manual || ["manuallyLocked", "manuallyVerified", "deliberatelyUntimed"].contains(status)
        let timed = word["start"]?.number != nil && word["end"]?.number != nil && word.reliable
        func span(_ row: PyDict) -> PyValue { .list([.int(Int((row.start * rate).rounded(.toNearestOrEven))), .int(Int((row.end * rate).rounded(.toNearestOrEven)))]) }
        var result = PyDict([
            ("id", word["occurrenceID"] ?? .str(String(index))), ("references", word["sourceWordIDs"] ?? []), ("performed", word["text"] ?? ""),
            ("span", timed ? span(word) : .none), ("kind", word["kind"] ?? "unknown"), ("manual", .bool(manual)),
            ("onset", word["onsetSource"] ?? .none), ("offset", word["offsetSource"] ?? .none),
        ])
        for (source, key, label) in [("supportedSyllables", "syllables", "text"), ("acousticPhones", "phones", "symbol"), ("supportedGroups", "groups", "text")] {
            result[key] = .list((word[source]?.listValue ?? []).compactMap { item in
                guard let row = item.dictValue, timed, !manual, word.start <= row.start, row.start < row.end, row.end <= word.end else { return nil }
                return .dict(PyDict([("span", span(row)), ("label", row[label] ?? .none), ("source", .str(source))]))
            })
        }
        return .dict(result)
    }

    /// Phrases: closely spaced words together.
    static func windows(_ words: [PyDict]) -> [PyValue] {
        var windows: [(PyValue, PyValue)] = []
        for word in words.enumerated().sorted(by: { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }).map(\.element) {
            guard word.end - word.start >= 0.02 else { continue }
            if let last = windows.last, word.start - last.1.number! <= 0.42 {
                windows[windows.count - 1].1 = pyMax(last.1, word["end"]!)
            } else { windows.append((word["start"]!, word["end"]!)) }
        }
        return windows.map { .list([$0.0, $0.1]) }
    }

    /// Peak, bass, voice, melody and quiet colours, in that order.
    func palette() -> [String] {
        func setting(_ key: String, _ fallback: String) -> PyValue { settings[key]?.ifTruthy ?? .str(fallback) }
        let swatches = settings["effectColors"]?.listValue ?? []
        let roles = swatches.count >= 5 ? [setting("accent", "#FFD400")] + swatches[1..<5]
            : [setting("accent", "#FFD400"), swatches.count >= 3 ? swatches[2] : "#8DCFFF", setting("active", "#FFFFFF"), "#C2A3EC", setting("inactive", "#8A99A8")]
        return roles.map { "#" + Self.hex($0) }
    }

    static func hex(_ value: PyValue?, _ fallback: String = "FFD400") -> String {
        let text = String((value?.string ?? "").stripped.drop { $0 == "#" })
        return text.utf8.count == 6 && LyricSubtitles.isColour(.str("#" + text)) ? text.uppercased() : fallback
    }

    /// `app.studio_summary`.
    func summary() -> PyDict {
        let edits = draft?.edits, timed = edits?.order.count { edits![$0] != nil } ?? 0
        let output = outputPath, party = settings["visualMode"]?.string == "party" && settings["extremeMode"]?.truthy == true
        func setting(_ key: String) -> PyValue { settings[key] ?? .none }
        let stages = sections["stages"]?.listValue ?? [], evidence = section("music", "evidence")
        return PyDict([
            ("name", .str(name)), ("output", output.map(PyValue.str) ?? .none),
            ("cover", .str(hasNeutralCover ? "Neutral background" : (cover as NSString).lastPathComponent)),
            ("lyrics", section("song", "lyricSource") ?? .none), ("duration", sections["song"]!["duration"]!), ("format", setting("format")), ("font", setting("font")),
            ("size", setting("sizeMode")), ("smartSize", setting("smartSize")),
            ("theme", settings["effectColors"]?.ifTruthy ?? .list([setting("accent"), setting("active"), setting("inactive")])),
            ("motionControls", setting("motionControls")), ("partyEffect", setting("partyEffect")), ("lyricPalette", setting("lyricPalette")),
            ("visualMode", setting("visualMode")), ("extremeMode", setting("extremeMode")), ("mode", party ? "extreme" : setting("visualMode")), ("waveform", setting("waveform")),
            ("face", .bool(settings.flag("face"))), ("vocals", .bool(companions.flag("vocals"))),
            ("remaining", .int(draft.map { draft in draft.editable.count { !draft.edits.contains($0) } } ?? 0)),
            ("timed", .int(timed)), ("plain", .int((edits?.order.count ?? 0) - timed)),
            ("performance", section("timing", "saved")?["summary"] ?? .none), ("stages", .list(stages)),
            ("stageSummary", stages.isEmpty ? .none : .str(Self.stageSummary(stages))),
            ("acousticSources", .list((evidence?["sources"]?.listValue ?? []).map { source in
                .dict(PyDict([("id", source["id"] ?? .none), ("role", source["role"] ?? .none), ("origin", source["origin"] ?? .none),
                              ("file", .str(((source["path"]?.string ?? "") as NSString).lastPathComponent)),
                              ("features", .list((source["features"]?.dictValue?.keys ?? []).sorted(by: OrderedJSON.precedes).map(PyValue.str))),
                              ("events", .list(Set((source["events"]?.listValue ?? []).compactMap { $0["kind"]?.string }).sorted(by: OrderedJSON.precedes).map(PyValue.str)))]))
            })),
            ("acousticWarnings", evidence?["warnings"] ?? []),
        ])
    }

    public var outputPath: String? { outputFolder.map { TrackDiscovery.join($0, outputName) } ?? section("media", "output")?.string }
    public var outputFolder: String?
    var outputName: String {
        PythonText.splitExtension((audio as NSString).lastPathComponent).stem + ((try? VideoFormat.named(settings["format"]?.string ?? ""))?.suffix ?? "") + ".mp4"
    }

    static func stageSummary(_ rows: [PyValue]) -> String {
        let missing = rows.filter { !["succeeded", "reused", "disabled", "kept", "not-needed"].contains($0["status"]?.string ?? "") }
        if missing.isEmpty { return "Every analysis stage that was switched on has run." }
        return "Prepared without: " + missing.map { row in
            let title = row["title"]?.string ?? ""
            return title.prefix(1).lowercased() + title.dropFirst()
        }.joined(separator: ", ") + "."
    }
}

/// Paths as Python's `os.path` and `pathlib` treat them.
enum PythonPath {
    static func resolved(_ path: String) -> String { ProjectManifest.realPath(path) }
    static func replacingSuffix(_ path: String, with suffix: String) -> String { String(path.dropLast(PythonText.suffix(path).count)) + suffix }
    static func normalised(_ path: String) -> String { ProjectManifest.withoutDots(path) }
}
