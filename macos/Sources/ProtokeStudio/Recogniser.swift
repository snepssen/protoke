import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// Finds a recording's words (`app.recognise_song`): those any recogniser
/// heard before, else those of the first one that works now. Hand corrections
/// belong to exactly the words they were made on, so words are replaced only
/// when someone asks for that.
struct Recogniser {
    /// Nothing was sung, as far as the recogniser can tell.
    struct NoTimedWords: Error { let kept: String }

    let tools: PreparationTools, cache: String, ffmpeg: String?
    let audio: String, voice: String?
    /// MacWhisper's command, when someone changed it.
    var command = ""
    let log: @Sendable (String) -> Void, advance: Advance

    /// What words are kept under: the recording, the voice, and who heard them.
    private struct Identity {
        let engine: PreparationTools.Recogniser, runtime: [(name: String, version: String)]
        var command: String?
        var facts: [(String, PyValue)] {
            engine.revision.isEmpty ? [("engine", .str(engine.name))] : [("engine", .str(engine.name)), ("model", .str(engine.revision)), ("runtime", .str(runtime.map { "\($0.name) \($0.version)" }.joined(separator: ", ")))]
        }
        #if os(macOS)
        private static let platform = "Darwin"
        #elseif os(Windows)
        private static let platform = "Windows"
        #else
        private static let platform = "Linux"
        #endif
        #if arch(arm64)
        private static let architecture = platform == "Linux" ? "aarch64" : "arm64"
        #else
        private static let architecture = platform == "Windows" ? "AMD64" : "x86_64"
        #endif
        var value: PyValue {
            .dict(PyDict([("contract", 1), ("engine", .str(engine.name)), ("model", engine.revision.isEmpty ? .none : .str(engine.revision)), ("runtime", .dict(PyDict(runtime.map { ($0.name, .str($0.version)) }))),
                          ("platform", .str(Self.platform)), ("architecture", .str(Self.architecture)), ("command", command.map(PyValue.str) ?? .none)]))
        }
    }

    private func place(_ identity: Identity) throws -> String {
        let key: PyValue = [.str(try FileIdentity.known(audio)), try voice.map { .str(try FileIdentity.known($0)) } ?? .none, identity.value]
        return cache + "/recognition/asr/" + SavedPerformance.sum(key) + ".json"
    }

    private static func hasWords(_ path: String) -> Bool { FileManager.default.contents(atPath: path).flatMap { try? PyValue.parse($0) }?.truthy ?? false }

    /// - chosen: a recogniser's name, or `auto` for any Parakeet.
    /// - reuse: false when someone asked to recognise the song again.
    func words(chosen: String, reuse: Bool, stages: inout StageRecords) async throws -> String {
        var known = chosen == "auto" ? tools.recognisers.filter { $0.name != Self.whisper } : tools.recognisers.filter { $0.name == chosen }
        #if os(macOS)
        // It is asked last: only when chosen, or when nothing of Protoke's own can run.
        if chosen == Self.macWhisper || chosen == "auto" && tools.hasMacWhisper && !known.contains(where: \.isUsable) {
            known.append(.init(name: Self.macWhisper, label: "MacWhisper (mw)", revision: "", command: ["mw"], runtime: "", hasModel: tools.hasMacWhisper, earlier: []))
        }
        #endif
        let usable = known.filter(\.isUsable), saved = (usable + known.filter { !$0.isUsable }).flatMap { engine in
            engine.name == Self.macWhisper ? [Identity(engine: engine, runtime: [], command: command)]
                : ((engine.runtime.map { [[(name: "native", version: $0)]] } ?? []) + engine.earlier).map { Identity(engine: engine, runtime: $0) }
        }
        try FileManager.default.createDirectory(atPath: cache + "/recognition/asr", withIntermediateDirectories: true)
        if reuse {
            // Every recogniser's saved words come before a new run. That one heard nothing only settles it for the first choice.
            let found = try saved.map { (identity: $0, path: try place($0)) }.filter { TrackDiscovery.isFile($0.path) }.map { ($0.identity, $0.path, Self.hasWords($0.path)) }
            for (identity, path, hasWords) in found.filter(\.2) + found.filter({ !$0.2 }) where hasWords || usable.isEmpty || identity.engine.name == usable[0].name {
                log("Reusing recognition for the same recording and engine.")
                stages.report("recognition", StageStatus.reused, "From an earlier recognition of the same recording.", identity.facts)
                return path
            }
        }
        guard !usable.isEmpty else {
            if chosen == Self.macWhisper { throw PreparedState.Unsupported("MacWhisper’s command-line tool is not installed. Install it from MacWhisper’s Advanced settings, or choose Automatic in Settings.") }
            if !["auto", "mlx-parakeet", "onnx-parakeet"].contains(chosen) { throw PreparedState.Unsupported("The speech recogniser chosen for this song is not part of Protoke. Choose Automatic in Settings.") }
            let waiting = known.contains { $0.runtime != nil && !$0.hasModel }
            throw PreparedState.Unsupported(waiting ? "The speech model is not installed. Set up speech recognition in Settings, or supply a timed JSON file beside each audio track."
                : "No speech recogniser of this build runs on this computer. Supply a timed JSON file beside each audio track.")
        }
        for (index, engine) in usable.enumerated() {
            let isOwn = engine.name != Self.macWhisper
            let identity = Identity(engine: engine, runtime: isOwn ? [(name: "native", version: engine.runtime!)] : [], command: isOwn ? nil : command), kept = try place(identity)
            do {
                let words = try await listen(engine)
                guard !words.isEmpty else { throw NoTimedWords(kept: kept) }
                try writeAtomically(PyValue.list(words.map(PyValue.dict)).dumped(), toPath: kept)
                log("Transcript saved: \((kept as NSString).lastPathComponent) (\(words.count) words)")
            } catch where !(error is NoTimedWords || error is CancellationError || Task.isCancelled || index == usable.count - 1) {
                var reason = error.localizedDescription
                while reason.hasSuffix(".") { reason.removeLast() }
                log("\(reason). Trying the next speech recogniser.")
                continue
            }
            // Asked to recognise again: older words found before these would hide them next time.
            for older in saved {
                let path = try place(older)
                if path == kept { break }
                if TrackDiscovery.isFile(path) { try? ExactFiles.move(path, path + ".replaced") }
            }
            stages.report("recognition", StageStatus.succeeded, "", identity.facts)
            return kept
        }
        throw PreparedState.Unsupported("Speech recognition did not run.")
    }

    /// Not one of Protoke's own, so there is no version to record.
    static let macWhisper = "macwhisper"
    /// Only its words from earlier are used.
    static let whisper = "faster-whisper"

    private func listen(_ engine: PreparationTools.Recogniser) async throws -> [Word] {
        advance("transcribing", 0)
        log("Transcribing with \(engine.label)")
        #if os(macOS)
        if engine.name == Self.macWhisper {
            let advance = advance
            return try await MacWhisper(template: command, environment: tools.environment).words(voice ?? audio) { advance("transcribing", 0.35 * $0) }
        }
        #endif
        log("Decoding audio")
        let source = voice ?? audio
        // Each engine is given the samples its Python original decoded for itself.
        let samples = engine.name == "mlx-parakeet" ? try SongAudio.samples(source, ffmpeg: ffmpeg).map { Float($0) / 32768 } : try SongAudio.floats(source, rate: 16_000, ffmpeg: ffmpeg)
        try Task.checkCancellation()
        let (advance, log) = (advance, log)
        let answer = try await LineTool(engine.command + ["-"], input: samples.withUnsafeBufferPointer { Data(buffer: $0) }, environment: tools.environment).run { line in
            guard line.hasPrefix("progress:") else { return }       // the runtime's own warnings
            let parts = String(line.dropFirst(9)).stripped.split(separator: " ", maxSplits: 1)
            guard let first = parts.first, let fraction = Double(first) else { return }
            advance("transcribing", 0.35 * max(0, min(1, fraction)))
            if parts.count > 1 { log(String(parts[1])) }
        }
        let document = try? PyValue.parse(answer.output)
        guard answer.status == 0, let rows = document?["words"]?.listValue else {
            throw PreparedState.Unsupported("Speech recognition failed: " + (document?["error"]?.string ?? "the recogniser stopped (code \(answer.status))"))
        }
        return Self.normalised(rows)
    }

    /// `transcribe.normalise_words`: in order, inside the recording, and long enough to see.
    static func normalised(_ rows: [PyValue]) -> [Word] {
        rows.compactMap { row -> Word? in
            let text = (row["text"]?.string ?? "").stripped
            guard !text.isEmpty else { return nil }
            let first: Double = row["start"]?.number ?? 0
            var start = pyMax(0, first), end: Double = row["end"]?.number ?? start
            if end < start { swap(&start, &end) }
            return PyDict([("text", .str(text)), ("start", .float(start)), ("end", .float(pyMax(end, start + 0.04)))])
        }.stablySorted { $0.start < $1.start }
    }
}
