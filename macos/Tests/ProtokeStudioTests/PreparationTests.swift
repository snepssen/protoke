import Foundation
#if os(macOS)
import SQLite3
#endif
import Testing
@testable import ProtokeDirector
@testable import ProtokeProject
@testable import ProtokeStudio

/// Songs prepared from scratch, without a real recogniser or model. The full comparison with
/// Python is `scripts/preparation_oracle.py`.
@Suite struct PreparationTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-prepare-\(UUID().uuidString)")
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
        func path(_ name: String) -> String { url.appendingPathComponent(name).path }
        /// One second of silence at 16 kHz.
        func song(_ name: String = "Song.wav") throws -> String {
            var file = Data("RIFF".utf8)
            func add(_ value: Int, _ bytes: Int) { for i in 0..<bytes { file.append(UInt8(value >> (8 * i) & 255)) } }
            add(36 + 32_000, 4); file += Data("WAVEfmt ".utf8); add(16, 4); add(1, 2); add(1, 2); add(16_000, 4); add(32_000, 4); add(2, 2); add(16, 2)
            file += Data("data".utf8); add(32_000, 4); file += Data(count: 32_000)
            try file.write(to: url.appendingPathComponent(name))
            return path(name)
        }
        /// A stand-in for a recogniser.
        func tool(_ name: String, _ lines: String) throws -> String {
            try Data("#!/bin/sh\n\(lines)\n".utf8).write(to: url.appendingPathComponent(name))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path(name))
            return path(name)
        }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        func add(_ line: String) { lock.withLock { kept.append(line) } }
        var all: [String] { lock.withLock { kept } }
    }

    private func word(_ text: String, _ start: Double, _ end: Double) -> Word { PyDict([("text", .str(text)), ("start", .float(start)), ("end", .float(end))]) }

    // MARK: Running a tool

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func aToolIsHeardLineByLineAndGivesItsWholeAnswer() async throws {
        let folder = try Folder(), heard = Lines()
        let tool = try folder.tool("tool", "echo 'progress: 0.5 half' >&2; printf 'last' >&2; cat; cat")
        let input = Data(repeating: 7, count: 300_000)
        let answer = try await LineTool([tool], input: input).run { heard.add($0) }
        #expect(answer.status == 0 && answer.output == input)
        #expect(heard.all == ["progress: 0.5 half", "last"])
    }

    #if !os(Windows)
    @Test func cancellingStopsTheToolFirst() async throws {
        let folder = try Folder(), heard = Lines(), started = ContinuousClock.now
        let tool = try folder.tool("tool", "echo $$ >&2; exec sleep 60")
        let work = Task { try await LineTool([tool]).run { heard.add($0) } }
        while heard.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(started.duration(to: .now) < .seconds(20))
        #expect(kill(pid_t(heard.all[0])!, 0) != 0)
    }
    #endif

    // MARK: Recognition

    private func engine(_ name: String, _ command: String, runtime: String? = "1", model: Bool = true) -> PreparationTools.Recogniser {
        .init(name: name, label: name, revision: "r", command: [command], runtime: runtime, hasModel: model, earlier: [[(name: "package", version: "2")]])
    }

    private func recogniser(_ folder: Folder, _ audio: String, _ engines: [PreparationTools.Recogniser], _ log: Lines = Lines()) -> Recogniser {
        var tools = PreparationTools()
        tools.recognisers = engines
        return Recogniser(tools: tools, cache: folder.path("cache"), ffmpeg: nil, audio: audio, voice: nil, log: { log.add($0) }, advance: { _, _ in })
    }

    private let answer = #"cat > /dev/null; echo '{"words": [{"text": " b ", "start": 0.6, "end": 0.6}, {"text": "a", "start": -1, "end": 0.5}, {"text": " ", "start": 0, "end": 1}]}'"#

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func wordsAreKeptAndReusedUntilAskedForAgain() async throws {
        let folder = try Folder(), audio = try folder.song(), tool = try folder.tool("hear", answer + "; echo run >> \"$0.runs\"")
        let subject = recogniser(folder, audio, [engine("mlx-parakeet", tool)])
        func runs() -> Int { (try? String(contentsOfFile: tool + ".runs", encoding: .utf8))?.split(separator: "\n").count ?? 0 }
        var stages = StageRecords()
        let first = try await subject.words(chosen: "auto", reuse: true, stages: &stages)
        #expect(stages.status("recognition") == StageStatus.succeeded && runs() == 1)
        let words = try PyValue.parse(Data(contentsOf: URL(fileURLWithPath: first))).listValue!.compactMap(\.dictValue)
        #expect(words.map(\.text) == ["a", "b"] && words.map(\.start) == [0, 0.6] && words[1].end > words[1].start)
        #expect(try await subject.words(chosen: "auto", reuse: true, stages: &stages) == first)
        #expect(stages.status("recognition") == StageStatus.reused && runs() == 1)
        _ = try await subject.words(chosen: "auto", reuse: false, stages: &stages)
        #expect(stages.status("recognition") == StageStatus.succeeded && runs() == 2)
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func savedWordsOutliveTheirRecogniser() async throws {
        let folder = try Folder(), audio = try folder.song(), tool = try folder.tool("hear", answer)
        var stages = StageRecords()
        let kept = try await recogniser(folder, audio, [engine("mlx-parakeet", tool)]).words(chosen: "auto", reuse: true, stages: &stages)
        let gone = [engine("mlx-parakeet", tool, model: false)]
        #expect(try await recogniser(folder, audio, gone).words(chosen: "auto", reuse: true, stages: &stages) == kept && stages.status("recognition") == StageStatus.reused)
        await #expect(throws: PreparedState.Unsupported.self) {
            var stages = StageRecords()
            _ = try await recogniser(folder, audio, gone).words(chosen: "auto", reuse: false, stages: &stages)
        }
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func theNextRecogniserTakesOverAndSaysWhy() async throws {
        let folder = try Folder(), audio = try folder.song(), log = Lines()
        let broken = try folder.tool("broken", "cat > /dev/null; echo '{\"error\": \"No memory.\"}'; exit 1"), works = try folder.tool("works", answer)
        let subject = recogniser(folder, audio, [engine("mlx-parakeet", broken), engine("onnx-parakeet", works)], log)
        var stages = StageRecords()
        _ = try await subject.words(chosen: "auto", reuse: true, stages: &stages)
        #expect(stages.rows.first?["engine"] == "onnx-parakeet")
        #expect(log.all.contains { $0.contains("No memory. Trying the next speech recogniser.") })
        await #expect(throws: PreparedState.Unsupported.self) { try await subject.words(chosen: "mlx-parakeet", reuse: false, stages: &stages) }
        await #expect(throws: PreparedState.Unsupported.self) { try await subject.words(chosen: "faster-whisper", reuse: true, stages: &stages) }
    }

    #if os(macOS)
    @Test func theMacWhisperCommandIsSplitAsAShellWouldAndANameNeverIs() throws {
        #expect(try MacWhisper.arguments(MacWhisper.defaultCommand, input: "/a b/It's \"it\" $(x).mp3") == ["mw", "transcribe", "--persist", "/a b/It's \"it\" $(x).mp3"])
        #expect(try MacWhisper.arguments("mw  'two words' a\\ b \"c\\\"d\" ''", input: "") == ["mw", "two words", "a b", "c\"d", ""])
        for wrong in ["", "mw \"open", "mw end\\"] { #expect(throws: PreparedState.Unsupported.self) { try MacWhisper.arguments(wrong, input: "") } }
    }

    @Test func macWhisperWordsComeFromItsAnswerOrTheNewestSessionInItsLibrary() async throws {
        let folder = try Folder(), database = folder.path("main.sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open(database, &handle) == SQLITE_OK)
        let made = sqlite3_exec(handle, """
            CREATE TABLE session (id BLOB, originalFilename TEXT, originalExtension TEXT, dateCreated TEXT, dateDeleted TEXT);
            CREATE TABLE transcriptline (sessionId BLOB, orderIndex INTEGER, start INTEGER, "end" INTEGER, text TEXT, wordsJson TEXT);
            INSERT INTO session VALUES (x'01', 'Song', 'wav', '2026-01-01', NULL), (x'02', 'Song', 'wav', '2026-02-01', NULL), (x'03', 'Song', 'wav', '2026-03-01', '2026-03-02'), (x'04', 'Song', 'mp3', '2026-04-01', NULL);
            INSERT INTO transcriptline VALUES (x'01', 0, 0, 900, 'old', NULL), (x'02', 1, 2000, 2500, 'whole line', NULL), (x'03', 0, 0, 900, 'deleted', NULL), (x'04', 0, 0, 900, 'other', NULL),
                (x'02', 0, 500, 1500, 'x', '[{"text": " new ", "startTime": 500, "endTime": 900}, {"text": "words", "startTime": 900, "endTime": 1500}]');
            """, nil, nil, nil)
        sqlite3_close(handle)
        #expect(made == SQLITE_OK)
        let before = try Data(contentsOf: URL(fileURLWithPath: database))
        let found = try MacWhisper.saved(for: "/music/Song.wav", in: database)
        #expect(found.map(\.text) == ["new", "words", "whole line"] && found.map(\.start) == [0.5, 0.9, 2])
        #expect(try MacWhisper.saved(for: "/music/Other.wav", in: database).isEmpty)

        func run(_ body: String) async throws -> [String] {
            let tool = try folder.tool("mw", body)
            return try await MacWhisper(template: "'\(tool)' \"{input}\"", environment: nil, database: database).words("/music/Song.wav") { _ in }.map(\.text)
        }
        #expect(try await run("echo 'Transcribing 40%'") == ["new", "words", "whole line"])
        #expect(try await run(#"echo '{"segments": [{"words": [{"word": "printed", "start": 1, "end": 2}]}]}'"#) == ["printed"])
        await #expect(throws: PreparedState.Unsupported.self) { try await run("echo broken >&2; exit 4") }
        #expect(try Data(contentsOf: URL(fileURLWithPath: database)) == before)
    }
    #endif

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func aSongWithoutWordsIsNotAFailure() async throws {
        let folder = try Folder(), audio = try folder.song(), silent = try folder.tool("silent", "cat > /dev/null; echo '{\"words\": []}'")
        await #expect(throws: Recogniser.NoTimedWords.self) {
            var stages = StageRecords()
            _ = try await recogniser(folder, audio, [engine("mlx-parakeet", silent), engine("onnx-parakeet", silent)]).words(chosen: "auto", reuse: true, stages: &stages)
        }
    }

    // MARK: What is saved beside a song

    @Test func correctionsBelongToExactlyTheirWords() throws {
        let folder = try Folder(), audio = try folder.song(), words = [word("one", 0.1, 0.3)]
        var saved = PyDict([("version", 2), ("lines", .list([.list(words.map(PyValue.dict))])), ("audioSHA256", .str(try FileIdentity.known(audio))),
                            ("inputSignature", .str(SavedPerformance.sum(.list(try SavedPerformance.inputs(audio, nil, words, "", words)))))])
        try PyValue.dict(saved).dumped().write(to: URL(fileURLWithPath: SavedPerformance.sidecar(audio, ".performance.json")))
        #expect(try SavedPerformance.isMade(from: audio, nil, words, "", words))
        #expect(try !SavedPerformance.isMade(from: audio, nil, [word("one", 0.1, 0.31)], "", words))
        #expect(try !SavedPerformance.isMade(from: audio, nil, words, "one", words))
        try SavedPerformance.mark(audio, &saved, [("evidence", true)])
        #expect(SavedPerformance.hasEvidence(audio))
        #expect(try SavedPerformance.isMade(from: audio, nil, words, "", words))
    }

    // MARK: Stages and the pilot

    @Test func theLastReportOfAStageCounts() {
        var stages = StageRecords()
        stages.report("music", StageStatus.failed, "No.")
        stages.report("vocals", StageStatus.disabled)
        stages.report("music", StageStatus.succeeded, "", [("model", "m"), ("runtime", .none)])
        #expect(stages.rows.map { $0["stage"]?.string } == ["vocals", "music"])
        #expect(stages.rows[1]["model"] == "m" && stages.rows[1]["runtime"] == nil)
    }

    @Test func thePilotHearsWrittenSpellingsOnlyWhenTheirMatchIsUnique() {
        let published = [word("Hello", 1, 1.5), word("there", 2, 2.5).with(("manual", true)), word(" ", 3, 4)]
        let once = AcousticPilotRun.priors(published, recognised: [word("hallo", 1.05, 1.5)], supplied: true)
        #expect(once.count == 2 && once[0]["recognised"] == "hallo" && once[0]["supplied"] == "Hello" && once[1]["locked"] == true && once[1].isNone("supplied"))
        let twice = AcousticPilotRun.priors(published, recognised: [word("hal", 1, 1.5), word("lo", 1, 1.5)], supplied: true)
        #expect(twice[0].isNone("recognised"))
    }

    @Test func soundTimingThatCannotRunKeepsTheHighlighting() async throws {
        let folder = try Folder(), audio = try folder.song()
        var tools = PreparationTools(), stages = StageRecords()
        func run() async throws -> (pilot: PyDict, projection: PyValue) {
            try await WordSoundsRun.run(audio, voice: nil, folder: folder.url.path, words: [word("Hello", 1, 1.5)], tools: tools, cache: folder.path("cache"), stages: &stages, advance: { _, _ in })
        }
        var answer = try await run()
        #expect(answer.pilot["status"] == "fallback" && answer.projection.isNone && stages.status("sounds") == StageStatus.runtimeAbsent)
        (tools.aligner, tools.espeak) = ("/usr/bin/false", "/usr/bin/false")
        answer = try await run()
        #expect(stages.status("sounds") == StageStatus.modelAbsent)
        tools.wordSounds = audio
        answer = try await run()
        #expect(stages.status("sounds") == StageStatus.runtimeAbsent)
        tools.phonemes = .init(state: StageStatus.ready, folder: folder.url.path)
        answer = try await run()
        #expect(answer.pilot["method"] == "word-sounds" && stages.status("sounds") == StageStatus.modelIncompatible)
    }

    // MARK: Who prepares

    @Test func theServicePreparesOnlyWhatItDoesBetter() throws {
        let folder = try Folder(), audio = try folder.song()
        var context = StudioContext(defaults: PyDict([("compositionMode", "artwork"), ("separateVocals", true)]), face: { _ in .none }, clean: { $0 }, motion: { _ in 1 }, cache: folder.path("cache"), ffmpeg: nil)
        context.pilotAvailable = false
        func native(_ changes: [(String, PyValue)] = [], hears: Bool = true, separates: Bool = true, here: Bool = false) -> Bool {
            SongQueue.isComplete(.dict(PyDict([("tracks", [.dict(PyDict([("audio", .str(audio))]))]), ("recognise", true)] + changes)), context, canRecognise: hears, separation: (here: here, service: separates))
        }
        #expect(!native() && native(separates: false) && native([("separateVocals", false)]))
        #expect(!native([("separateVocals", false)], hears: false) && native([("recognise", false)], hears: false))
        #expect(!native([("separateVocals", false), ("engine", "faster-whisper")]) && native([("separateVocals", false), ("compositionMode", "legacy")]))
        #expect(!native([("recognise", false), ("director", true), ("stemMode", "multi-stem")]))
        // The model both have goes native. Demucs, the quick choice, is the service's.
        #expect(!native(here: true) && native([("separationQuality", "smooth")], here: true) && !native([("separationQuality", "smooth")]))
        #expect(native([("director", true), ("stemMode", "two-stem")], here: true) && !native([("director", true), ("stemMode", "multi-stem")], here: true))
        _ = try folder.song("Song (Vocals).wav")
        #expect(native())
    }
}

private extension PyDict {
    func isNone(_ key: String) -> Bool { self[key]?.isNone ?? true }

    #if os(macOS)
    /// The app's own route with a named, sealed profile. Needs local models, so it runs only when asked:
    /// `PROTOKE_TEST_PILOT_AUDIO`, `PROTOKE_TEST_PILOT_WORDS`, `PROTOKE_E23_CLI`, `PROTOKE_E24_MODELS`, `PROTOKE_ACOUSTIC_PROFILE`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PROTOKE_TEST_PILOT_AUDIO"] != nil)) func aSealedAcousticProfileRunsOnAWholeSong() async throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-profile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rows = readTable(environment["PROTOKE_TEST_PILOT_WORDS"]!)["words"]?.listValue ?? []
        let words = rows.compactMap(\.dictValue)
        var tools = PreparationTools(), stages = StageRecords()
        tools.pilot = environment["PROTOKE_E23_CLI"]; tools.espeak = AcousticQualification.locate("espeak-ng")?.path
        tools.pilotModels = AcousticQualification.defaultModels(environment: environment).path; tools.environment = environment
        let result = try await AcousticPilotRun.run(environment["PROTOKE_TEST_PILOT_AUDIO"]!, voice: nil, folder: folder.path, words: words, recognised: [], supplied: false, tools: tools, stages: &stages)
        #expect(result.pilot["status"]?.string == "ready" && result.pilot.flag("protectedProjection"))
        #expect(!words.isEmpty && !(result.projection.dictValue?["words"]?.listValue ?? []).isEmpty)
    }
    #endif
}
