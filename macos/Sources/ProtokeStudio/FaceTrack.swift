import Foundation
import ProtokeComposition
import ProtokeCharacter
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject
import ProtokeVoice

/// The character's track for the flat face (ASS) or the curved visor (JSON):
/// `app.build_face_track` around the native poses in `ProtokeCharacter`.
///
/// Poses are kept between edits. Colour, glow, place and size never move a mouth.
final class FaceTrack {
    private var observations: (key: PyValue, tempo: (bpm: Double?, phase: Double, confidence: Double), vocals: PyValue)?
    private var visorMotion: (identity: String, text: Data)?
    private var flatMotion: (identity: String, scale: Double, segments: [Segment], drawings: [String], lit: Bool)?
    private var evidence: PyDict?

    /// The part of the choreography that turns the head, from the song's score. Its way across the picture is the stage's.
    struct Dance {
        let key: String, rate: Double, roll, turn, lift, size: [Float]
        init?(_ score: PerformanceScore, key: String) {
            guard let roll = score.tracks["dance.roll"], let turn = score.tracks["dance.turn"], let lift = score.tracks["dance.lift"], let size = score.tracks["dance.size"] else { return nil }
            (self.key, rate, self.roll, self.turn, self.lift, self.size) = (key, Double(score.rate), roll, turn, lift, size)
        }
        func at(_ time: Double) -> (roll: Double, turn: Double, lift: Double, size: Double) {
            let place = min(Double(roll.count - 1), max(0, time * rate)), i = min(roll.count - 2, Int(place)), part = place - Double(i)
            func value(_ track: [Float]) -> Double { Double(track[i]) + Double(track[i + 1] - track[i]) * part }
            return (value(roll), value(turn), value(lift), value(size))
        }
    }

    private struct Segment { let start, end: Double, first, last: (Double, Double, Double), light: Double, drawing: Int }

    private static let profiles: [String: [Double]] = ["classic": [0, 0, 0, 0], "relaxed": [0.45, 0.40, 0.40, 0.45], "performer": [0.70, 0.69, 0.66, 0.72],
                                                       "theatrical": [0.93, 1, 0.96, 0.86], "party": [0.77, 0.87, 1, 1]]
    private static let interpretations = ["low resonance", "narrow tone", "frication", "register", "pulses", "retrigger"]
    private static let placements = ["upper": 0.34, "center": 0.46, "lower": 0.62]
    private static let headerKeys: Set<String> = ["faceColor", "accent", "faceGlow", "facePlacement", "faceScale", "_directorVisor"]

    static func curved(_ settings: PyDict) -> Bool { settings.text("faceVisor") == "curved" && settings.text("faceStyle") == "matrix" }
    private static func expressive(_ settings: PyDict) -> Bool { settings.text("visorPerformance", "classic") != "classic" || curved(settings) }

    /// `app.face_in_scene`.
    static func isShown(_ settings: PyDict, _ plan: PyDict?) -> Bool {
        let layout = plan?["layout"]?.dictValue
        return layout?.flag("composition") == true ? layout!.flag("visor") : settings.flag("face")
    }

    /// The track as a file's contents.
    func document(_ song: PreparedState, _ published: Timeline, plan: PyDict?, surface: Bool, context: StudioContext, dance: Dance? = nil) throws -> Data {
        let visor = plan?["layout"]?["visor"]?.ifTruthy
        var settings = song.settings
        if let visor {
            settings["_directorVisor"] = visor
            settings["faceScale"] = pyMin(.float(song.settings.number("faceScale", 0.62)), visor.listValue![2])
        }
        let displayed = song.shown(published.words), words = displayed ?? published.words
        let scenes = plan?["scenes"]?.listValue ?? []
        let identity = try DirectorInputs.identity(.list([
            .list(published.words.map(PyValue.dict)), .dict(song.settings.removing(Look.lyricsOnly).removing(Self.headerKeys)), .bool(plan?.flag("layout") ?? false),
            .list(scenes.map { .list([$0["start"] ?? .none, $0["character"] ?? .none]) })] + (dance.map { [.str($0.key)] } ?? [])))
        let expression = settings["faceExpression"]?.string ?? "visor"
        let resting = settings["faceDials"]?.ifTruthy.map(context.clean) ?? context.face(expression)
        let rest = PyValue.dict(PyDict([("eye", .list(resting["eye"]!.dictValue!.values)), ("mouth", .list(resting["mouth"]!.dictValue!.values)),
                                        ("sharpness", resting["sharpness"]!)]))
        let config = Self.controls(settings)
        let columns = Look.fraction(settings["faceColumns"], 36, 20, 160)
        func performance() throws -> PyDict {
            let (tempo, vocals) = try observe(song, context.ffmpeg)
            return try self.performance(song, words, displayed, published, settings, config, tempo, vocals, layout: plan?.flag("layout") == true ? scenes : [])
        }
        if surface, Self.curved(settings) {
            if visorMotion?.identity != identity {
                var performance = try performance()
                if let dance {
                    func packed(_ values: [Float]) -> PyValue { .str(Packed.text(values.map(Double.init))) }
                    performance["dance"] = .dict(PyDict([("rate", .float(dance.rate)), ("roll", packed(dance.roll)), ("turn", packed(dance.turn)), ("lift", packed(dance.lift))]))
                }
                let request = PyDict([("rest", rest), ("sampleRate", performance["sampleRate"]!), ("performance", .dict(performance)), ("columns", .int(Int(columns)))])
                visorMotion = (identity, try VisorMotion.answer(PyValue.dict(request).dumped()))
            }
            var text = visorMotion!.text
            text.removeLast()
            text.append(contentsOf: ", ".utf8)
            text.append(PyValue.dict(Self.header(config, settings)).dumped().dropFirst())
            return text
        }
        let format = try VideoFormat.named(settings.text("format"))
        let width = pyMin(Double(format.width), Double(format.height) * 1.35) * pyMax(0.15, pyMin(settings.number("faceScale", 0.62), 1.2)), scale = width / 1000
        if flatMotion?.identity != identity || flatMotion?.scale != scale {
            let performance = Self.expressive(settings) ? try performance() : nil
            let (tempo, vocals) = try observe(song, context.ffmpeg)
            let reduced = settings.flag("directorReducedMotion") || settings.text("automationPreset") == "reduced-motion"
            let flat = PyDict([
                ("duration", .float(song.duration)), ("stepRate", 24.0), ("motion", .float(settings.number("faceMotion", 1) * context.motion(expression))),
                ("blink", .float(settings.number("faceBlink", 5))), ("tempo", .float(tempo.bpm.flatMap { $0 == 0 ? nil : $0 } ?? 100)), ("phase", .float(tempo.phase)),
                ("confidence", .float(tempo.confidence)), ("seed", 20260906), ("columns", .int(settings["faceColumns"]?.number.map(Int.init) ?? 36)),
                ("matrix", .bool(settings.text("faceStyle", "solid") == "matrix")), ("reduced", .bool(reduced)), ("manualTempo", .bool(settings.flag("bpm"))),
                ("words", performance != nil ? [] : .list(words.map(Self.word))), ("vocals", performance != nil ? .none : vocals), ("scale", .float(scale)),
            ])
            let request = PyDict([("rest", rest), ("performance", performance.map(PyValue.dict) ?? .none), ("flat", .dict(flat))])
            let answer = try PyValue.parse(VisorMotion.flat(PyValue.dict(request).dumped()))
            let segments = answer["segments"]!.listValue!.map { row -> Segment in
                let v = row.listValue!.map { $0.number! }
                return Segment(start: v[0], end: v[1], first: (v[2], v[3], v[4]), last: (v[5], v[6], v[7]), light: v[8], drawing: Int(v[9]))
            }
            flatMotion = (identity, scale, segments, answer["drawings"]!.listValue!.map { $0.string! },
                          performance != nil || vocals["evidence"]?.truthy == true && !reduced)
        }
        return Data(flatDocument(settings, format, width, visor?.listValue?.compactMap(\.number), dance).utf8)
    }

    // MARK: What the character hears

    /// Beat and voice, measured once for each source (`app.face_observations`).
    private func observe(_ song: PreparedState, _ ffmpeg: String?) throws -> (tempo: (bpm: Double?, phase: Double, confidence: Double), vocals: PyValue) {
        let settings = song.settings, shared = settings.flag("faceSound") || Self.expressive(settings) ? song.section("acoustic", "shared") : Optional<PyValue>.none
        let key: PyValue = .list([settings["bpm"] ?? .none, settings["faceVocals"] ?? .none, song.companions["vocals"] ?? .none, .bool(shared != nil)])
        if let observations, observations.key == key { return (observations.tempo, observations.vocals) }
        let audio = URL(fileURLWithPath: song.audio), structure = song.section("music", "structure")
        let manual = settings["bpm"].map { $0.number ?? $0.string.flatMap(Double.init) ?? 0 } ?? 0
        let tempo: (Double?, Double, Double)
        if shared != nil, let structure, !settings.flag("bpm") { tempo = (structure["tempo"]!["bpm"]?.number, 0, 1.7) }
        else if manual > 0 { tempo = (pyMax(40, pyMin(manual, 240)), 0, 1) }
        else { let found = try heard(audio, ffmpeg) { try Tempo.estimate($0) }; tempo = (found.bpm, found.bpm == nil ? 0 : found.phase, found.bpm == nil ? 0 : found.confidence) }
        let vocals: PyValue
        if let shared { vocals = .dict(try sharedEvidence(shared, song).with(("includeGaps", .bool(settings.flag("faceVocals"))))) }
        else if !(settings["faceVocals"]?.truthy ?? true) { vocals = .none }
        else if let track = try voiceTrack(song) { vocals = Self.track(track.levels, track.strengths, threshold: 0.12) }
        else {
            let stem = song.companions["vocals"]?.string
            let measured = try heard(stem.map { URL(fileURLWithPath: $0) } ?? audio, ffmpeg) { try VoiceMeasure($0, isolated: stem != nil) }
            vocals = Self.track(measured.levels, measured.strengths, threshold: stem != nil ? 0.12 : 0.5)
        }
        observations = (key, tempo, vocals)
        return (tempo, vocals)
    }

    /// Measures a file, through a copy made by FFmpeg when it is in a format only FFmpeg reads.
    private func heard<Answer>(_ audio: URL, _ ffmpeg: String?, _ measure: (URL) throws -> Answer) throws -> Answer {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-heard-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: place) }
        return try measure(URL(fileURLWithPath: SongAudio.readable(audio.path, ffmpeg: ffmpeg, folder: place)))
    }

    private static func track(_ levels: [Double], _ strengths: [Double], threshold: Double) -> PyValue {
        .dict(PyDict([("levels", .str(Packed.text(levels))), ("strengths", .str(Packed.text(strengths))), ("frameRate", 50.0),
                      ("threshold", .float(threshold)), ("evidence", .none)]))
    }

    /// The voice in the musical evidence (`app.evidence_for_visor`).
    private func voiceTrack(_ song: PreparedState) throws -> (levels: [Double], strengths: [Double])? {
        guard let evidence = song.section("music", "evidence"), song.settings.flag("faceVocals") else { return nil }
        let sources = evidence["sources"]?.listValue ?? []
        guard let source = ["vocals", "backing-vocals"].lazy.compactMap({ role in sources.first { $0["role"]?.string == role } }).first else { return nil }
        let request = PyDict([("stepUs", evidence["stepUs"]!), ("offsetUs", source["offsetUs"] ?? 0), ("durationUs", evidence["durationUs"]!),
                              ("intensity", song.expanded(source["features"]!["intensity"]!)), ("activity", song.expanded(source["features"]!["activity"]!))])
        return try JSONDecoder().decode(SharedVoice.self, from: PyValue.dict(request).dumped()).measured()
    }

    /// The vocal timeline's events and channels as the character reads them.
    static func evidence(_ timeline: PyValue, _ sources: PyValue, _ structure: PyValue?) throws -> AcousticEvidence {
        let decoder = JSONDecoder()
        return try AcousticEvidence(decoder.decode(AcousticEvidence.Timeline.self, from: timeline.dumped()), mixed: !(sources.listValue ?? []).contains { $0["role"]?.string == "vocals" },
                                    structure: structure.map { try decoder.decode(AcousticEvidence.Structure.self, from: $0.dumped()) })
    }

    private func sharedEvidence(_ shared: PyValue, _ song: PreparedState) throws -> PyDict {
        if let evidence { return evidence }
        let timeline = song.expanded(shared["timeline"]!), channels = timeline["channels"]!
        let structure = shared["grouped"]?.truthy == true ? song.section("music", "structure").map(song.expanded) : Optional<PyValue>.none
        let e = try Self.evidence(timeline, shared["sources"] ?? [], structure)
        func packed(_ values: [Double]) -> PyValue { .str(Packed.text(values)) }
        func channel(_ name: String) -> PyValue { packed(channels[name]!.listValue!.map { $0.number! }) }
        // Tags are numbered among those that occur, in order.
        let used = Set(e.classes).sorted { AcousticEvidence.tags[$0] < AcousticEvidence.tags[$1] }
        let number = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($1, Double($0)) })
        let groove: PyValue = e.groove.map { .dict(PyDict([("grid", .float($0.grid)), ("phases", packed($0.phases)), ("gains", packed($0.gains))])) } ?? .none
        let row = PyDict([
            ("levels", packed(e.levels)), ("strengths", packed(e.activity)), ("frameRate", .float(1 / channels["hop"]!.number!)), ("threshold", .float(AcousticEvidence.threshold)),
            ("evidence", .dict(PyDict([
                ("rate", timeline["sampleRate"]!), ("duration", timeline["duration"] ?? 0), ("includeGaps", true), ("times", packed(e.times)), ("f0", channel("f0")),
                ("voicing", channel("voicing")), ("centroid", channel("centroid")), ("continuity", packed(e.continuity)), ("attack", packed(e.attack)),
                ("release", packed(e.release)), ("light", packed(e.light)), ("classes", packed(e.classes.map { number[$0]! })),
                ("tags", .list(used.map { .str(AcousticEvidence.tags[$0]) })), ("groove", groove)]))),
        ])
        evidence = row
        return row
    }

    // MARK: The performance request (native_character.py)

    private static func word(_ word: PyDict) -> PyValue {
        let status = (word["timingStatus"] ?? word["status"])?.string, phones = word["acousticPhones"]?.listValue ?? []
        let follow = !word.manual && word["timingStatus"]?.string != "manuallyLocked" && word["timingStatus"]?.string != "manuallyVerified"
        let locked = word.manual || word.flag("manualUntimed") || ["manuallyLocked", "manuallyVerified", "deliberatelyUntimed"].contains(status)
        let visemes = (word["visemes"]?.listValue ?? []).filter { $0["shape"]?.string != nil && isPlain($0["start"]) && isPlain($0["end"]) }
        return .dict(PyDict([
            ("text", word["text"] ?? ""), ("start", word["start"]!), ("end", word["end"]!), ("reliable", .bool(word.reliable)),
            ("untimed", .bool(word.flag("manualUntimed") || word["status"]?.string == "deliberatelyUntimed")), ("locked", .bool(locked)), ("measured", .bool(!phones.isEmpty)),
            ("phones", .list(follow ? phones.map { .list([$0["start"]!, $0["end"]!, $0["symbol"]!]) } : [])),
            ("visemes", .list(visemes.map { .list([$0["start"]!, $0["end"]!, $0["shape"]!]) })),
        ]))
    }
    private static func isPlain(_ value: PyValue?) -> Bool { switch value { case .int?, .float?: true; default: false } }

    static func controls(_ settings: PyDict) -> PyDict {
        let raw = settings["visorControls"]?.dictValue ?? PyDict(), profile = profiles[settings.text("visorPerformance")] ?? profiles["classic"]!
        func value(_ key: String, _ fallback: Double, _ low: Double = 0, _ high: Double = 1) -> PyValue { .float(Look.fraction(raw[key], fallback, low, high)) }
        var result = PyDict(zip(["expression", "head", "rhythm", "glow"], profile).map { ($0, value($0, $1)) })
        for (key, fallback, low, high) in [("articulation", 0.55, 0, 1), ("eyes", 0.70, 0, 1), ("shell", 0.58, 0, 1), ("reflectivity", 0.32, 0, 1), ("curvature", 0.72, 0.25, 1),
                                           ("verticalCurvature", 0.66, 0.25, 1), ("brightnessMin", 0.63, 0.32, 1), ("brightnessMax", 0.98, 0.45, 1)] as [(String, Double, Double, Double)] {
            result[key] = value(key, fallback, low, high)
        }
        let yes = PyValue.bool(true), no = PyValue.bool(false)
        result["reduceMotion"] = .bool(raw["reduceMotion"] == yes || settings["directorReducedMotion"] == yes || settings.text("automationPreset") == "reduced-motion")
        result["reduceFlashing"] = .bool(raw["reduceFlashing"] != no)
        result["hue"] = .bool(raw["hue"] == yes)
        result["interpretations"] = .list(interpretations.filter { raw[$0] != no }.map(PyValue.str))
        result["brightnessMax"] = pyMax(result["brightnessMin"]!, result["brightnessMax"]!)
        return result
    }

    private func performance(_ song: PreparedState, _ words: [PyDict], _ displayed: [PyDict]?, _ published: Timeline, _ settings: PyDict, _ config: PyDict,
                             _ tempo: (bpm: Double?, phase: Double, confidence: Double), _ vocals: PyValue, layout scenes: [PyValue]) throws -> PyDict {
        let pilot = song.section("acoustic", "pilot")?["status"]?.string == "ready"
        let native = pilot ? readTable(song.folder + "/native-ownership.json")["analysis"]?.dictValue ?? PyDict() : PyDict()
        let trace = native["trajectory"]?.listValue ?? [], lead = native["lane"]?.string == "lead"
        let rate = native["rate"]?.ifTruthy ?? vocals["evidence"]?["rate"] ?? 48000
        func packed(_ values: [Double]) -> PyValue { .str(Packed.text(values)) }
        func moments(_ role: String) -> PyValue { packed((native["events"]?.listValue ?? []).filter { $0["role"]?.string == role }.map { $0["sample"]!.number! }) }
        let observations: PyValue = trace.isEmpty ? .none : .dict(PyDict([("lead", .bool(lead)), ("trajectory", packed(trace.flatMap { row -> [Double] in
            func value(_ key: String) -> Double { row[key]?.number ?? .nan }
            return [row["sample"]!.number!, row["pitchHz"]?.number ?? 0, value("continuity"), value("frication"), row["voiced"]?.truthy == true ? 1 : 0,
                    lead ? row["relativeLevelDB"]!.number! : 0, value("pitchStrength"), value("upwardShape"), value("downwardShape"), value("renewal")]
        })), ("onsets", moments("onset")), ("releases", moments("release"))]))
        let analysis = song.section("music", "analysis"), evidence = song.section("music", "evidence")
        let bands = song.table(analysis?["bands"])
        guard bands.allSatisfy({ $0.count >= 4 }) else { throw PreparedState.Unsupported.measurements }
        let music: PyValue = analysis.map { .dict(PyDict([("waveform", packed(song.numbers($0["waveform"]) ?? [])), ("bands", packed(bands.flatMap { $0.prefix(4) })),
                                                          ("origin", $0["origin"] ?? 0)])) } ?? .none
        let stems = (evidence?["sources"]?.listValue ?? []).filter { ["drums", "bass"].contains($0["role"]?.string) }.compactMap { stem -> PyValue? in
            guard let intensity = song.numbers(stem["features"]?["intensity"]), !intensity.isEmpty else { return nil }
            return .dict(PyDict([("intensity", packed(intensity)), ("offset", stem["offsetUs"] ?? 0)]))
        }
        let projection = pilot ? Presentation.shown(song.section("acoustic", "projection")?.dictValue, published: published.words, displayed: displayed) : nil
        let staged = scenes.first?["character"]?.truthy == true
        // The mouth follows every sound that was found, also where the lyrics are not divided that far.
        let finest = projection?["schema"]?.string == Presentation.soundTiming ? "sound" : "adaptive"
        return PyDict([
            ("duration", .float(song.duration)), ("sampleRate", rate), ("words", .list(words.map(Self.word))),
            ("controls", .dict(PyDict(["expression", "head", "rhythm", "glow", "articulation", "eyes", "brightnessMin", "brightnessMax", "reduceMotion", "reduceFlashing",
                                       "hue", "interpretations"].map { ($0, config[$0]!) }))),
            ("seed", .int(Int(Look.fraction(settings["visorSeed"], 1729, 0, 2_147_483_647)))), ("blink", .float(Look.fraction(settings["faceBlink"], 5, 2, 14))),
            ("motion", .float(Look.fraction(settings["faceMotion"], 1, 0, 2))), ("vocalMouth", .bool(settings["faceVocals"]?.truthy ?? true)),
            ("tempo", .dict(PyDict([("bpm", .float(Look.fraction(tempo.bpm.map(PyValue.float), 100, 40, 240))), ("phase", .float(tempo.phase)), ("confidence", .float(tempo.confidence))]))),
            ("projection", projection.map { row in .dict(PyDict([("rate", row["masterRate"]!), ("words", .list(row["words"]!.listValue!.map { entry in
                let parts = (entry["presentation"]?[finest] ?? entry["presentation"]?["adaptive"])?.listValue ?? []
                return .dict(PyDict([("text", entry["text"]!), ("start", entry["startSample"]!), ("end", entry["endSample"]!), ("cuts", .list(parts.dropFirst().map { $0["startSample"]! }))]))
            }))])) } ?? .none),
            ("scenes", staged ? .list(scenes.map { scene in .dict(PyDict([("start", scene["start"]!)] + ["movement", "gaze", "light"].map { ($0, scene["character"]![$0]!) })) }) : .none),
            ("cues", .dict(PyDict([("rate", rate), ("step", evidence?["stepUs"] ?? 40000), ("vocals", vocals), ("music", music), ("native", observations), ("stems", .list(stems))]))),
        ])
    }

    // MARK: What only colours and places the face

    private static func header(_ config: PyDict, _ settings: PyDict) -> PyDict {
        let text = Array((settings["faceColor"]?.ifTruthy ?? settings["accent"]?.ifTruthy)?.string ?? "#4FE3F5")
        let parts = [1, 3, 5].map { $0 + 1 < text.count ? UInt8(String(text[$0..<$0 + 2]), radix: 16) : nil }
        let colour: PyValue = parts.contains(nil) ? [0.31, 0.89, 0.96] : .list(parts.map { .float(Double($0!) / 255) })
        let raw = settings["visorControls"]?.dictValue ?? PyDict(), place = settings["_directorVisor"]?.ifTruthy?.listValue
        return PyDict([
            ("color", colour), ("glow", settings["faceGlow"] ?? true), ("placement", place?[1] ?? .float(placements[settings.text("facePlacement")] ?? 0.34)),
            ("horizontalCenter", place?[0] ?? 0.5), ("scale", .float(Look.fraction(settings["faceScale"], 0.62, 0.15, 1.2))),
            ("shell", .float(raw["showShell"] == .bool(true) ? Look.fraction(raw["shell"], 0.58) : 0)), ("reflectivity", config["reflectivity"]!),
            ("curvature", config["curvature"]!), ("verticalCurvature", config["verticalCurvature"]!),
            ("geometry", .dict(PyDict([("width", 1.21), ("height", 0.69), ("taper", 0.15), ("slope", -0.18), ("depth", .float(Look.fraction(raw["muzzleDepth"], 0.45, 0.22, 0.72))),
                                       ("wrap", .float(0.22 + 0.34 * config.number("curvature", 0))), ("curl", .float(0.36 + 0.42 * config.number("verticalCurvature", 0)))]))),
        ])
    }

    private static let assHeader = """
    [Script Info]
    Title: Lyric video face
    ScriptType: v4.00+
    PlayResX: %WIDTH%
    PlayResY: %HEIGHT%
    WrapStyle: 2
    ScaledBorderAndShadow: yes

    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Face,Arial,20,%COLOUR%,%COLOUR%,&H000000&,&H00000000,0,0,0,0,100,100,0,0,1,0,0,7,0,0,0,1

    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Text

    """

    private func flatDocument(_ settings: PyDict, _ format: VideoFormat, _ faceWidth: Double, _ region: [Double]?, _ dance: Dance?) -> String {
        let width = Double(format.width), height = Double(format.height), motion = flatMotion!, glow = settings["faceGlow"]?.truthy ?? true
        let colour = LyricSubtitles.colour("#" + PreparedState.hex(settings["faceColor"]?.ifTruthy ?? settings["accent"]?.ifTruthy ?? "#FFD400", "4FE3F5"))
        let x = region.map { width * $0[0] } ?? width / 2, y = region.map { height * $0[1] } ?? height * (Self.placements[settings.text("facePlacement")] ?? 0.34)
        func fixed(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }
        /// The head's turn in steps of a twenty-fourth of a second, drawn by the subtitle renderer before it fills the shapes.
        func turned(_ dance: Dance, _ s: Segment, _ height: Double) -> String {
            // Where libass draws a cue: on hundredths of a second.
            let start = (s.start * 100).rounded() / 100, end = (s.end * 100).rounded() / 100, count = max(1, Int(((end - start) * 24).rounded(.up)))
            func pose(_ time: Double) -> String {
                let at = dance.at(time), part = end > start ? (time - start) / (end - start) : 0, tilt = s.first.2 + (s.last.2 - s.first.2) * part
                // libass looks from 312.5 pixels away.
                func angle(_ slope: Double) -> Double { asin(min(0.5, max(-0.5, slope * 312.5 / height))) * 180 / .pi }
                return "\\frz\(fixed(tilt - at.roll * 180 / .pi, 3))\\fry\(fixed(-angle(at.turn), 3))\\frx\(fixed(angle(at.lift), 3))\\fscx\(fixed(at.size * 100, 2))\\fscy\(fixed(at.size * 100, 2))"
            }
            var out = pose(start), before = out
            for i in 1...count {
                let from = Double(i - 1) / Double(count) * (end - start), to = Double(i) / Double(count) * (end - start), next = pose(start + to)
                if next != before { out += "\\t(\(pyRoundInt(from * 1000)),\(pyRoundInt(to * 1000)),\(next))"; before = next }
            }
            return out
        }
        var out = Self.assHeader.replacingOccurrences(of: "%WIDTH%", with: "\(format.width)").replacingOccurrences(of: "%HEIGHT%", with: "\(format.height)")
            .replacingOccurrences(of: "%COLOUR%", with: colour)
        for s in motion.segments {
            var rotation = "\\frz\(fixed(s.first.2, 2))"
            if let dance { rotation = turned(dance, s, height) } else if abs(s.last.2 - s.first.2) > 0.01 { rotation += "\\t(\\frz\(fixed(s.last.2, 2)))" }
            var finish = glow ? "\\bord9\\3c\(colour)\\3a&H70&\\blur11" : "\\bord0\\blur1.2"
            if motion.lit {
                let brightness = s.light / 24
                if glow { finish = "\\bord\(fixed(6 + 3 * brightness, 1))\\3c\(colour)\\3a&H\(Equaliser.hex(pyRoundInt(188 - 70 * brightness)))&\\blur\(fixed(6 + 5 * brightness, 1))" }
                finish += "\\1a&H\(Equaliser.hex(pyRoundInt(255 * (1 - brightness))))&"
            }
            out += "Dialogue: 0,\(LyricSubtitles.time(s.start)),\(LyricSubtitles.time(s.end)),Face,,0,0,0,{\\an7\\move(\(fixed(x + s.first.0 * faceWidth, 1)),\(fixed(y + s.first.1 * faceWidth, 1)),"
                + "\(fixed(x + s.last.0 * faceWidth, 1)),\(fixed(y + s.last.1 * faceWidth, 1)))\(rotation)\\shad0\\1c\(colour)\(finish)\\p1}\(motion.drawings[s.drawing])\n"
        }
        return out
    }
}
