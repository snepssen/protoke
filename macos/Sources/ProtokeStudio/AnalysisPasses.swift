import Foundation
import ProtokeDirector
import ProtokeProject

/// Where preparation says how far it is.
typealias Advance = @Sendable (_ stage: String, _ fraction: Double) -> Void

/// The lines an analyser reports its progress with.
private func follow(_ line: String, _ stage: (String) -> Void, _ progress: (Double) -> Void) {
    let line = line.stripped
    if line.hasPrefix("stage:") { stage(String(line.dropFirst(6))) }
    else if line.hasPrefix("progress:"), let fraction = Double(line.dropFirst(9)) { progress(max(0, min(1, fraction))) }
}

/// A folder for one run of a tool, beside where its result will be kept.
private func working<Result>(in place: String, _ name: String, _ step: (String) async throws -> Result) async throws -> Result {
    let folder = "\(place)/\(name)-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    return try await step(folder)
}

/// Music-aware word timing and vocal events (`acoustic_performance.py`). The
/// keys of its cache are the service's, so neither repeats the other's work.
struct MusicPass {
    static let version = 1
    private static let explanations = [
        StageStatus.modelAbsent: "The music-lyrics model is not installed. The speech recogniser's own timing is used. Set it up in Settings.",
        StageStatus.modelIncompatible: "The installed music-lyrics model is not the pinned one. The speech recogniser's own timing is used.",
        StageStatus.runtimeAbsent: "This build cannot run the music-lyrics model. The speech recogniser's own timing is used.",
        StageStatus.runtimeIncompatible: "This build's ONNX Runtime does not open. The speech recogniser's own timing is used.",
    ]
    let tools: PreparationTools, cache: String

    private static func identity(_ path: String?) -> PyValue {
        guard let path, let stamp = FileStamp(URL(fileURLWithPath: path)) else { return .none }
        return [.str(PythonPath.normalised(path)), .int(Int(stamp.size)), .int(Int(stamp.modified))]
    }

    func run(_ audio: String, stem: String?, words: [Word], lyrics: String, stages: inout StageRecords, advance: @escaping Advance) async throws -> (timeline: PyDict, path: String)? {
        let state = tools.music.state, model = ModelCatalogue.musicLyrics
        guard let tool = tools.aligner, [StageStatus.ready, StageStatus.modelAbsent, StageStatus.modelIncompatible].contains(state) else {
            stages.report("music", state, Self.explanations[state] ?? "")
            return nil
        }
        let plain = PyValue.list(words.map { .dict(PyDict([("text", $0["text"]!), ("start", .float($0.start)), ("end", .float($0.end))])) })
        let version: PyValue = tools.alignerRuntime.map(PyValue.str) ?? .none, root = cache + "/recognition"
        let key = SavedPerformance.sum([.int(Self.version), .str(model.revision), Self.identity(audio), Self.identity(stem), plain, .str(lyrics), Self.identity(tool), version])
        let place = root + "/performance", kept = "\(place)/\(key).json"
        func answer(_ status: String) -> (timeline: PyDict, path: String)? {
            guard let timeline = FileManager.default.contents(atPath: kept).flatMap({ try? PyValue.parse($0) })?.dictValue else { return nil }
            let events = timeline["events"]?.listValue ?? []
            stages.report("music", status, "", [("runtime", version), ("model", .str(model.revision)), ("words", .int(timeline["words"]?.listValue?.count ?? 0)),
                                                ("events", .int(events.count)), ("eventsWithoutWords", .int(events.count { $0["unlabelled"]?.truthy ?? false }))])
            return (timeline, kept)
        }
        if TrackDiscovery.isFile(kept) {
            if let known = answer(StageStatus.reused) { return known }
            try? FileManager.default.removeItem(atPath: kept)
        }
        // Only now: removing the model keeps the timing of songs it already analysed.
        guard state == StageStatus.ready else { stages.report("music", state, Self.explanations[state] ?? ""); return nil }
        advance("acoustic", 0.36)
        let finished = try await working(in: place, "perform") { folder in
            let transcript = folder + "/transcript.json", output = folder + "/timeline.json", text = folder + "/lyrics.txt"
            try plain.dumped().write(to: URL(fileURLWithPath: transcript))
            var command = [tool, "perform", "--audio", audio, "--transcript", transcript, "--model-dir", tools.music.folder,
                           "--cache", root + "/music-posteriors", "--memory", "auto", "--output", output]
            if let stem { command += ["--stem", stem] }
            if !lyrics.stripped.isEmpty {
                try Data(lyrics.utf8).write(to: URL(fileURLWithPath: text))
                command += ["--lyrics", text]
            }
            let ended = try await LineTool(command, environment: tools.environment).run { line in
                follow(line, { _ in advance("acoustic", 0.36) }, { advance("acoustic", 0.36 + 0.08 * $0) })
            }
            guard ended.status == 0 else { return false }
            return (try? ExactFiles.move(output, kept)) != nil
        }
        if finished, let made = answer(StageStatus.succeeded) { return made }
        stages.report("music", StageStatus.failed, "The analysis stopped before it finished. The speech recogniser's own timing is used.", [("runtime", version), ("model", .str(model.revision))])
        return nil
    }

    /// The words with their timing from both recognisers.
    static func words(_ timeline: PyDict) -> [Word] {
        (timeline["words"]?.listValue ?? []).compactMap(\.dictValue).map { word in
            let row = PyDict([("text", word["text"]!), ("start", .float(word.start)), ("end", .float(word.end)), ("timing", word["timing"] ?? .none)])
            return word["language"]?.ifTruthy.map { row.with(("language", $0)) } ?? row
        }
    }

    static func summary(_ timeline: PyDict) -> String {
        let events = timeline["events"]?.listValue ?? [], passages = timeline["passages"]?.listValue ?? [], counts = timeline["counts"]
        return "\(timeline["words"]?.listValue?.count ?? 0) words (\(counts?["retimed"]?.integer ?? 0) starts refined, \(counts?["gapInserts"]?.integer ?? 0) recovered, "
            + "\(passages.count { $0["decision"] == "replace" }) passages re-recognised), \(events.count) vocal events, "
            + "\(events.count { $0["unlabelled"]?.truthy ?? false }) without words, \(String(format: "%.0f", timeline["activity"]?["activeSeconds"]?.number ?? 0)) s of vocal activity"
    }
}

/// Sounds inside words, and the performed timeline they make
/// (`performance_timing.recognise`). A saved one is kept while it still holds.
struct PhonemePass {
    private static let explanations = [
        StageStatus.modelAbsent: "The phoneme model is not installed. Set it up in Settings.",
        StageStatus.modelIncompatible: "The installed phoneme model is not the pinned one. Set it up again in Settings.",
        StageStatus.runtimeAbsent: "This build cannot run the phoneme model, or eSpeak NG is missing.",
        StageStatus.runtimeIncompatible: "This build's ONNX Runtime does not open.",
    ]
    private static let ran = [StageStatus.succeeded, StageStatus.reused], noWords = "There are no words to look inside."
    let tools: PreparationTools, cache: String
    let audio: String, stem: String?, raw: [Word], lyrics: String, baseline: [Word], duration: PyValue
    /// The lines of the supplied lyrics.
    let written: [String]?

    /// - portable: the song is a project's, which keeps its timing wherever it is.
    /// - keep: holds on to a saved performance whatever it was made from.
    func run(portable: Bool, keep: Bool, stages: inout StageRecords, log: @escaping @Sendable (String) -> Void, advance: @escaping Advance) async throws -> (performance: PyDict, edits: String) {
        let sum = try FileIdentity.known(audio), edits = SavedPerformance.sidecar(audio, ".performance.sync.json"), saved = SavedPerformance.read(audio)
        let model = tools.phonemes.state == StageStatus.ready && tools.aligner != nil && tools.espeak != nil ? tools.phonemes.folder : nil
        let inputs = try SavedPerformance.inputs(audio, stem, raw, lyrics, baseline), signature = SavedPerformance.sum(.list(inputs))
        let version: PyValue = tools.alignerRuntime.map(PyValue.str) ?? .none, revision = PyValue.str(ModelCatalogue.phonemes.revision), root = cache + "/recognition"
        func key(analysed: Bool) -> String { SavedPerformance.sum(.list(inputs + [analysed ? [revision, version] : .none, .int(PerformedTiming.version)])) }
        // Sounds found before the model was removed stay.
        let kept = [StageStatus.modelAbsent, StageStatus.modelIncompatible].contains(tools.phonemes.state) && !readTable("\(root)/\(key(analysed: true)).phonetics.json").isEmpty
        let key = key(analysed: model != nil || kept), silent = lyrics.stripped.isEmpty

        let release = saved["version"]?.number
        if release == 1 || release == 2, saved["audioSHA256"]?.string == sum, saved.flag("lines") {
            let current = release == Double(SavedPerformance.version), same = current && saved["inputSignature"]?.string == signature
            let listened = saved.flag("report") || Self.ran.contains(saved.text("phonemes"))
            let deferred = model != nil && !silent && !saved.flag("report")
            let edited = try TrackDiscovery.isFile(edits) && !TimingDraft(path: edits, lines: saved["lines"]!, duration: duration, earlier: saved["earlier"]?.dictValue).edits.order.isEmpty
            if current && saved["key"]?.string == key && !deferred || edited || portable && same || model == nil && same && listened || keep {
                log("Reusing the saved performance.")
                if listened { stages.report("phonemes", StageStatus.reused, "From this song's saved timing.", SavedPerformance.sounds(saved["lines"])) }
                else if silent { stages.report("phonemes", StageStatus.notNeeded, Self.noWords) }
                else { stages.report("phonemes", StageStatus.kept, "The saved timing was made without this stage and stays as it was.") }
                guard let restored = SavedPerformance.restored(saved, written: written, edits: edits, observed: raw) else { return (saved, edits) }
                try writeAtomically(PyValue.dict(restored).dumped(), toPath: SavedPerformance.sidecar(audio, ".performance.json"))
                log("The supplied lyrics' words were put back where recognised ones had taken their place.")
                return (restored, edits)
            }
        }

        var report = PyDict(), place: String?
        var state = silent ? "No timed lyrics found" : "ASR timing · acoustic model unavailable in Settings"
        var outcome = (status: tools.phonemes.state, detail: Self.explanations[tools.phonemes.state] ?? "")
        if silent { outcome = (StageStatus.notNeeded, Self.noWords) }
        if model != nil || kept, !silent {
            let cached = "\(root)/\(key).phonetics.json"
            report = readTable(cached)
            outcome = (StageStatus.reused, "From an earlier analysis of the same recording and words.")
            if report.isEmpty, let model, let tool = tools.aligner, let espeak = tools.espeak {
                if try await analyse(model, tool, espeak, root, cached, log, advance) {
                    report = readTable(cached)
                    outcome = (StageStatus.succeeded, "")
                } else {
                    state = "ASR timing · acoustic analysis could not finish"
                    outcome = (StageStatus.failed, "The analysis stopped before it finished. Word timing is not affected.")
                }
            }
            if !report.isEmpty { (place, state) = (cached, "Acoustic timing ready") }
        }
        advance("karaoke", 0.85)
        var (lines, summary) = try PerformedTiming.project(report, raw: raw, baseline: baseline, duration: duration)
        summary["analysis"] = .str(state)
        let performed = PerformedTiming.value(lines), looked = model != nil || kept
        stages.report("phonemes", outcome.status, outcome.detail, [("runtime", looked ? version : .none), ("model", looked ? revision : .none)]
                      + (Self.ran.contains(outcome.status) ? SavedPerformance.sounds(performed) : []))
        guard !lines.isEmpty else { return (PyDict([("summary", .dict(summary))]), edits) }
        var value = PyDict([("version", .int(SavedPerformance.version)), ("audioSHA256", .str(sum)), ("key", .str(key)), ("lines", performed), ("summary", .dict(summary)),
                            ("report", place.map(PyValue.str) ?? .none), ("inputSignature", .str(signature)), ("phonemes", .str(outcome.status))])
        if let restored = SavedPerformance.restored(value, written: written, edits: edits, report: report, observed: raw) { value = restored }
        try writeAtomically(PyValue.dict(value).dumped(), toPath: SavedPerformance.sidecar(audio, ".performance.json"))
        return (value, edits)
    }

    private func analyse(_ model: String, _ tool: String, _ espeak: String, _ root: String, _ target: String, _ log: @escaping @Sendable (String) -> Void, _ advance: @escaping Advance) async throws -> Bool {
        try await working(in: root, "analysis") { folder in
            let request = folder + "/request.json", output = folder + "/result.json"
            try PyValue.dict(SavedPerformance.content(raw, lyrics, baseline)).dumped().write(to: URL(fileURLWithPath: request))
            let command = [tool, "recognise", "--project", request, "--audio", audio, "--model", model + "/onnx/model_quantized.onnx", "--onnx-vocab", model + "/vocab.json",
                           "--espeak", espeak, "--cache", root + "/posteriors", "--output", output] + (stem.map { ["--stem", $0] } ?? [])
            let steps = ["articulation": 0.45, "reconstructing": 0.72, "refining": 0.78, "karaoke": 0.85]
            let ended = try await LineTool(command, environment: tools.environment).run { line in
                if !line.hasPrefix("stage:"), !line.hasPrefix("progress:") { if !line.stripped.isEmpty, !line.contains("cpuid_info warning") { log(line.stripped) }; return }
                follow(line, { if let step = steps[$0] { advance($0, step) } }, { advance("articulation", 0.45 + 0.25 * $0) })
            }
            guard ended.status == 0 else { return false }
            return (try? ExactFiles.move(output, target)) != nil
        }
    }
}

/// The vocal events of a song for the face, the scenes and the review
/// (`performance_evidence.project`), or nil when the analysis is incomplete.
enum SharedEvidence {
    static func project(_ timeline: PyDict, stem: String?, evidence: MusicEvidence?, structure: PyValue?) -> PyDict? {
        let channels = timeline["channels"], count = channels?["level"]?.listValue?.count ?? 0
        guard timeline["schema"] == "protoke.acoustic-performance/2", count > 0, timeline["sampleRate"]?.number ?? 0 > 0, channels?["hop"]?.number ?? 0 > 0,
              channels?["origin"] != nil, timeline["events"]?.listValue != nil,
              ["f0", "voicing", "high", "low", "flatness", "centroid"].allSatisfy({ channels?[$0]?.listValue?.count == count }) else { return nil }
        func row(_ id: String, _ role: String) -> PyValue { .dict(PyDict([("id", .str(id)), ("role", .str(role)), ("offsetUs", 0)])) }
        var sources = (evidence?.sources ?? []).map { source in
            PyValue.dict(PyDict(["id", "role", "sha256", "offsetUs"].compactMap { key in source.track.row[key].map { (key, $0) } }))
        }
        if sources.isEmpty { sources = [row("master", "master")] }
        if stem != nil, !sources.contains(where: { $0["role"] == "vocals" }) { sources.append(row("lead", "vocals")) }
        let shared = PyDict([("timeline", .dict(timeline)), ("sources", .list(sources)), ("grouped", .bool(structure != nil)), ("includeGaps", true)])
        guard (try? FaceTrack.evidence(.dict(timeline), .list(sources), structure)) != nil else { return nil }
        return shared
    }
}
