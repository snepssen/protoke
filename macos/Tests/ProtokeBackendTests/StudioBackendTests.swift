import Foundation
import Testing
@testable import ProtokeBackend
import ProtokeCore
import ProtokeDirector
import ProtokeProject

/// A private home folder, removed with the test.
private final class Home: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-backend-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var presets: URL { Locations.configuration(environment: ["HOME": url.path]).appendingPathComponent("face-presets.json") }

    func backend(session: Bool = false, _ extra: [String: String] = [:]) -> NativeBackend {
        var variables = ["HOME": url.path, "PATH": "/usr/bin:/bin"]
        variables.merge(extra) { $1 }
        return NativeBackend(StudioEnvironment(executables: nil, variables: variables), session: session)
    }
}

private struct Native: StudioBackend {
    let implementation = StudioImplementation.native
    let failure: StudioAPI.Failure?
    func handles(_ operation: StudioOperation, path: String, _ body: StudioSettings?) -> Bool { operation == .defaults }
    func perform(_ operation: StudioOperation, path: String, _ body: StudioSettings?) async throws -> Data {
        if let failure { throw failure }
        return Data("{}".utf8)
    }
}

@Suite struct RoutingTests {
    @Test func nativeOnlyModeNamesWhatItCannotDoAndHasNoWayToStartPython() async throws {
        let client = StudioClient(native: Native(failure: nil), legacy: nil)
        _ = try await client.data("api/defaults")
        #expect(client.performed == [.defaults: .native])
        #expect(client.implementation(of: .prepare) == nil)
        await #expect(throws: StudioUnavailable(.prepare, .notYetNative)) { try await client.data("api/studio/prepare", [:]) }
        #expect(client.performed[.prepare] == nil)
    }

    @Test func pythonStartsOnlyForWhatNeedsIt() async throws {
        let started = Counter()
        let legacy = LegacyStudio { started.add(); throw StudioAPI.Failure.request("No service here.") }
        let client = StudioClient(native: Native(failure: nil), legacy: legacy)
        _ = try await client.data("api/defaults")
        #expect(try await legacy.askIfRunning("api/implementations", nil) == nil)
        #expect(started.count == 0 && !legacy.isRunning)
        #expect(client.implementation(of: .prepare) == .python)
        await #expect(throws: StudioAPI.Failure.self) { try await client.data("api/studio/prepare", [:]) }
        #expect(started.count == 1 && client.performed[.prepare] == nil)
    }

    /// A native failure is reported, not handed to Python to try again.
    @Test func aNativeFailureStaysAFailure() async throws {
        let started = Counter()
        let client = StudioClient(native: Native(failure: .request("Disk full.")), legacy: LegacyStudio { started.add(); throw CancellationError() })
        await #expect(throws: StudioAPI.Failure.self) { try await client.data("api/defaults") }
        #expect(started.count == 0)
    }

    /// The queue lives in the service's memory. When that is gone, the window
    /// must hear so and be able to leave the queue.
    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func aQueueWhoseServiceDiedCanBeLeft() async throws {
        let home = try Home(), script = home.url.appendingPathComponent("service.sh")
        // Announces itself like the service, answers nothing and ends after a moment.
        try Data("#!/bin/sh\nfor last; do :; done\nprintf '{\"url\":\"http://127.0.0.1:9\",\"token\":\"x\"}' > \"$last\"\n/bin/sleep 0.3\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let started = Counter()
        let legacy = LegacyStudio {
            started.add()
            return try await StudioService.launch(backend: home.url, python: script, environment: [:])
        }
        let client = StudioClient(native: Native(failure: nil), legacy: legacy)
        #expect(await legacy.state() == .notNeeded)
        _ = try? await client.data("api/studio/prepare", [:])
        try await Task.sleep(for: .seconds(1))
        #expect(await legacy.state() == .stopped)
        await #expect(throws: StudioAPI.Failure.self) { try await client.data("api/status/abc") }
        await #expect(throws: StudioAPI.Failure.self) { try await client.data("api/studio/word", ["jobId": .string("abc")]) }
        _ = try await client.data("api/studio/discard", ["jobId": .string("abc")])
        #expect(started.count == 1)
    }

    @Test func everyRouteOfTheWindowHasAName() {
        for path in ["api/status/abc", "api/studio/abc/0/track", "api/studio/automation-routes", "api/studio/project-save", "api/face/save"] {
            #expect(StudioOperation(path: path) != nil, "\(path)")
        }
        #expect(StudioOperation(path: "api/studio/nothing") == nil)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

@Suite struct NativeBackendTests {
    @Test func theWindowOpensOnAComputerWithNothingInstalled() async throws {
        let home = try Home(), backend = home.backend()
        let defaults = try JSONDecoder().decode(StudioSettings.self, from: await backend.perform(.defaults, path: "", nil))
        // FFmpeg and MacWhisper are looked for in fixed places, so this computer may have them.
        let engines = (defaults["engines"]?.array ?? []).compactMap(\.fields).filter { $0["name"]?.text != "macwhisper" }
        #expect(!engines.isEmpty && engines.allSatisfy { $0["available"]?.flag == false && $0["reason"]?.text?.isEmpty == false })
        let status = try JSONDecoder().decode(StudioSettings.self, from: await backend.perform(.componentStatus, path: "", [:]))
        #expect(status["speech"]?.fields?["ready"]?.flag == false)
        #expect(status["separation"]?.fields?["demucs"]?.flag == false)
        #expect(!FileManager.default.fileExists(atPath: home.presets.path))
    }

    /// Only the Mac app can time sounds, so only it offers the model, and says what is missing.
    @Test func soundTimingIsOfferedWhereItCanRun() async throws {
        let backend = try Home().backend()
        let defaults = try JSONDecoder().decode(StudioSettings.self, from: await backend.perform(.defaults, path: "", nil))
        let status = try JSONDecoder().decode(StudioSettings.self, from: await backend.perform(.componentStatus, path: "", [:]))
        #if os(macOS)
        #expect(defaults["wordSoundsAvailable"]?.flag == false && defaults["wordSoundsNeeds"]?.text == "Its model is not installed. Set it up in Settings.")
        #expect(status["soundTiming"]?.fields?["ready"]?.flag == false)
        #else
        #expect(defaults["wordSoundsAvailable"] == nil && status["soundTiming"] == nil)
        #endif
    }

    @Test func aSavedFaceKeepsItsNeighboursAndItsCrookedSmile() async throws {
        let home = try Home(), backend = home.backend()
        try FileManager.default.createDirectory(at: home.presets.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine = #"{"Mine": {"eye": {"openness": 0.7}, "mouth": {"skew": 0.31}, "motion": 0.4}}"#
        try Data(mine.utf8).write(to: home.presets)
        let before = try await backend.perform(.facePresets, path: "", [:])
        _ = try await backend.perform(.faceSave, path: "", ["name": .string("Other"), "dials": .object([:])])
        _ = try await backend.perform(.faceDelete, path: "", ["name": .string("Other")])
        #expect(try await backend.perform(.facePresets, path: "", [:]) == before)
    }

    @Test func anUnreadablePresetFileIsNeverReplaced() async throws {
        let home = try Home(), backend = home.backend()
        try FileManager.default.createDirectory(at: home.presets.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data(#"{"Mine": {"eye": "#.utf8)
        try damaged.write(to: home.presets)
        await #expect(throws: (any Error).self) { try await backend.perform(.faceSave, path: "", ["name": .string("New"), "dials": .object([:])]) }
        #expect(try Data(contentsOf: home.presets) == damaged)
    }

    /// Two spellings of one accent are two names in the file, but equal Swift strings.
    @Test func namesThatOnlyLookAlikeAreBothKept() async throws {
        let home = try Home(), backend = home.backend()
        try FileManager.default.createDirectory(at: home.presets.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"Caf\u{E9}\": {\"sharpness\": 0.1}, \"Cafe\u{301}\": {\"sharpness\": 0.9}}".utf8).write(to: home.presets)
        _ = try await backend.perform(.faceSave, path: "", ["name": .string("Other"), "dials": .object([:])])
        _ = try await backend.perform(.faceDelete, path: "", ["name": .string("Cafe\u{301}")])
        let stored = try OrderedJSON.parse(Data(contentsOf: home.presets)).fields ?? []
        #expect(stored.map { Array($0.0.utf8) } == [Array("Caf\u{E9}".utf8), Array("Other".utf8)])
        #expect(stored.first?.1["sharpness"]?.double == 0.1)
    }

    @Test func aDamagedMotionValueIsAnErrorNotACrash() async throws {
        let backend = try Home().backend()
        for motion in [1e25, -1e300, .infinity] {
            await #expect(throws: StudioAPI.Failure.self) { try await backend.perform(.facePreview, path: "", ["dials": .object([:]), "motion": .number(motion)]) }
        }
    }

    /// The app crashed: its own log is empty, and the service closed its log a moment later.
    @Test func theEventsBeforeACrashAreShown() async throws {
        let home = try Home(), folder = Locations.diagnostics(environment: ["HOME": home.url.path])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func log(_ letter: String, _ active: Bool, _ codes: [String], age: Double) throws {
            let file = folder.appendingPathComponent("session-\(String(repeating: letter, count: 32)).json")
            let events = codes.map { "{\"code\": \"\($0)\", \"time\": \"2026-12-22T10:00:00+00:00\"}" }.joined(separator: ",")
            try Data("{\"active\": \(active), \"events\": [\(events)]}".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
        }
        try log("a", false, ["RENDER.STARTED", "RENDER.DEVICE_LOST"], age: 10)
        try log("b", true, [], age: 60)
        try log("c", false, ["PREVIEW.RENDER_FAILED"], age: 600)
        let backend = home.backend(session: true)
        let report = try OrderedJSON.parse(await backend.perform(.diagnostics, path: "", nil))["report"]
        #expect(report?["previousUnexpectedTermination"]?.flag == true)
        #expect(report?["previousEvents"]?.items?.compactMap { $0["code"]?.text } == ["RENDER.STARTED", "RENDER.DEVICE_LOST"])
        await backend.close()
    }

    /// Two backends may run at once: the app and a support session that crashed.
    @Test func aReportHoldsNoPrivatePathAndSurvivesItsSession() async throws {
        let home = try Home(), backend = home.backend(session: true)
        let report = try JSONDecoder().decode(StudioSettings.self, from: await backend.perform(.diagnostics, path: "", nil))
        let text = try #require(report["reportJSON"]?.text)
        #expect(!text.contains(home.url.path) && !text.contains(NSHomeDirectory()))
        let bundle = home.url.appendingPathComponent("bundle.zip")
        _ = try await backend.perform(.diagnosticsSave, path: "", ["snapshot": report["snapshot"]!, "path": .string(bundle.path)])
        #expect(try Data(contentsOf: bundle).prefix(2) == Data("PK".utf8))
        await backend.close()
    }

    @Test func removingAModelNeedsAYes() async throws {
        let backend = try Home().backend()
        await #expect(throws: StudioAPI.Failure.self) { try await backend.perform(.componentRemove, path: "", ["component": .string("speech")]) }
    }

    @Test func aFolderNeedsNoServiceToBeRead() async throws {
        let home = try Home(), backend = home.backend()
        let song = home.url.appendingPathComponent("Song.wav")
        try Data("x".utf8).write(to: song)
        let found = try OrderedJSON.parse(await backend.perform(.expand, path: "", ["path": .string("~"), "kind": .string("audioFolder")]))
        #expect(found["paths"]?.items?.compactMap(\.text) == [song.path])
        let nothing = try OrderedJSON.parse(await backend.perform(.expand, path: "", ["path": .string("/not/there")]))
        #expect(nothing["error"]?.text == "No such file or folder: /not/there")
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func pythonIsUsedOnlyForACheckoutThatWasNamedAndNeverRunToLookAtIt() throws {
        let home = try Home(), python = home.url.appendingPathComponent("env/bin/python3.13")
        try FileManager.default.createDirectory(at: python.deletingLastPathComponent(), withIntermediateDirectories: true)
        // It would leave a file behind if anything ran it.
        try Data("#!/bin/sh\ntouch \"$HOME/ran\"\n".utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        try FileManager.default.createDirectory(at: home.url.appendingPathComponent("env/lib/python3.13/site-packages/onnx_asr"), withIntermediateDirectories: true)
        let variables = ["HOME": home.url.path, "PATH": "", "PROTOKE_PYTHON": python.path]
        let ordinary = StudioEnvironment(executables: nil, variables: variables)
        #expect(ordinary.nativeOnly && ordinary.python == nil && ordinary.backend == nil)
        // A folder without the service is not a checkout.
        #expect(StudioEnvironment(executables: nil, variables: variables.merging(["PROTOKE_BACKEND": home.url.path]) { $1 }).nativeOnly)
        try Data().write(to: home.url.appendingPathComponent("app.py"))
        let named = variables.merging(["PROTOKE_BACKEND": home.url.path]) { $1 }, developer = StudioEnvironment(executables: nil, variables: named)
        #expect(developer.python?.has("onnx_asr") == true && developer.python?.has("torch") == false)
        #expect(StudioEnvironment(executables: nil, variables: named.merging(["PROTOKE_NATIVE_ONLY": "1"]) { $1 }).nativeOnly)
        #expect(!FileManager.default.fileExists(atPath: home.url.appendingPathComponent("ran").path))
    }

    #if os(Linux)
    @Test func aPersonsOwnPythonComesBeforeTheSystems() throws {
        let home = try Home(), files = FileManager.default
        func interpreter(_ path: String) throws {
            let file = home.url.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: file)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try Data().write(to: home.url.appendingPathComponent("app.py"))
        try interpreter("venv/bin/python3")
        let variables = ["HOME": home.url.path, "PROTOKE_BACKEND": home.url.path, "PATH": "\(home.url.path)/venv/bin:/usr/bin"]
        #expect(StudioEnvironment(executables: nil, variables: variables).python?.executable.path == home.url.path + "/venv/bin/python3")
        // Packages of the system's Python, of Debian's kind and of this person's.
        try interpreter("usr/bin/python3")
        for folder in ["usr/lib/python3.12", "usr/lib/python3/dist-packages/onnx_asr", ".local/lib/python3.12/site-packages/faster_whisper"] {
            try files.createDirectory(at: home.url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let system = PythonInstallation(executable: home.url.appendingPathComponent("usr/bin/python3"), home: home.url)
        #expect(system.has("onnx_asr") && system.has("faster_whisper") && !system.has("torch"))
        try Data().write(to: home.url.appendingPathComponent("usr/pyvenv.cfg"))
        #expect(!system.has("faster_whisper"))
    }
    #endif
}

@Suite struct UsageTests {
    private func settings(_ text: String) throws -> PyValue { try PyValue.parse(Data(text.utf8)) }

    @Test func exportsAreCountedAndLooksNamed() async throws {
        let home = try Home(), store = UsageStore(folder: home.url)
        let calm = try settings(##"{"font":"Élan","accent":"#ffffff"}"##), party = try settings(#"{"visualMode":"party","partyEffect":"spin"}"#)
        try await store.record(calm, effects: ["pulse", "pulse"])
        try await store.record(party, effects: ["spin"])
        try await store.record(party, effects: ["spin", "pulse"])
        try await store.savePreset("  Mine ", settings: calm)
        await #expect(throws: UsageStore.Failure.self) { try await store.savePreset("mine", settings: calm) }
        await #expect(throws: UsageStore.Failure.self) { try await store.savePreset("Other", look: "unknown") }
        await #expect(throws: UsageStore.Failure.self) { try await store.savePreset(" ", settings: calm) }
        // Another store reads the same file.
        let found = try await UsageStore(folder: home.url).snapshot()
        #expect(found["total"]?.double == 3)
        #expect(found["popular"]?.items?.map { $0["count"]?.double } == [2, 1])
        #expect(found["effects"]?.items?.map { $0["key"]?.text } == ["pulse", "spin"])
        #expect(found["presets"]?.items?.map { $0["name"]?.text } == ["Mine"])
        #expect(found["presets"]?.items?.first?["settings"]?["font"]?.text == "Élan")
        #expect(found["recent"]?.items?.count == 3)
    }
}
