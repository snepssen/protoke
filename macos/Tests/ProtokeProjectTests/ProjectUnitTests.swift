import Foundation
import Testing
@testable import ProtokeProject

/// Self-contained checks that run anywhere, without the research oracle.
struct ProjectUnitTests {
    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func portableSHA256MatchesKnownVectors() {
        #expect(FileIdentity.sha256(of: Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(FileIdentity.sha256(of: Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let long = Data(repeating: 0x61, count: 1_000_000)
        #expect(FileIdentity.sha256(of: long) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test func fileHashAgreesWithPortableHash() throws {
        let folder = try scratch()
        let file = folder.appendingPathComponent("a.bin")
        let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: file)
        #expect(try FileIdentity.sha256(of: file) == FileIdentity.sha256(of: data))
    }

    @Test func orderedJSONKeepsOrderNumbersAndUnicode() throws {
        let raw = Data(#"{"z": 1, "a": [1.50, -0, 1e5, true, null], "ż": "line\nquote\" \u0001 ✓", "z": 2}"#.utf8)
        let value = try OrderedJSON.parse(raw)
        #expect(value.keys == ["z", "a", "ż"])
        #expect(value["z"] == .number("2"))
        #expect(String(decoding: value.serialized(), as: UTF8.self)
                == #"{"z": 2, "a": [1.50, -0, 1e5, true, null], "ż": "line\nquote\" \u0001 ✓"}"#)
    }

    @Test func malformedJSONIsRejected() {
        for text in ["{", "[1,]", "{\"a\" 1}", "\"\u{01}\"", "01", "1.", "{} x", "tru"] {
            #expect(throws: OrderedJSON.Failure.self) { try OrderedJSON.parse(Data(text.utf8)) }
        }
    }

    @Test func atomicWriteReplacesWithoutLeavingTemporaries() throws {
        let folder = try scratch()
        let file = folder.appendingPathComponent("x.json")
        try writeAtomically(Data("1".utf8), to: file)
        try writeAtomically(Data("2".utf8), to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["x.json"])
    }

    @Test func corruptAndUnsafeProjectsAreRefused() throws {
        let folder = try scratch()
        let manifest = folder.appendingPathComponent(ProjectManifest.fileName)
        let digest = String(repeating: "a", count: 64)
        func project(_ path: String, mode: String = "portable", external: Bool = false) -> String {
            #"{"format": "protoke-project", "version": 1, "mode": "\#(mode)", "settings": {}, "assets": {"master": {"path": "\#(path)", "sha256": "\#(digest)", "external": \#(external)}}}"#
        }
        let refused: [(String, String)] = [
            ("{", "not valid JSON"),
            (#"{"format": "protoke-project"}"#, "unsupported schema"),
            (project("../x.wav"), "unsafe relative"),
            (project("/x.wav"), "unsafe relative"),
            (project("x.png"), "invalid asset reference"),
            (project("/x.wav", external: true), "inside the project folder"),
        ]
        for (text, message) in refused {
            try Data(text.utf8).write(to: manifest)
            #expect { try ProjectManifest.read(manifest) } throws: { ($0.localizedDescription).contains(message) }
        }
        try Data(project("x.wav").utf8).write(to: manifest)
        #expect(try ProjectManifest.inspect(manifest).issues == [ProjectManifest.Issue(asset: "master", status: "missing")])
        #expect { try ProjectManifest.openTrack(manifest) } throws: { $0.localizedDescription == "Relink these project assets before opening: master" }
        try Data(project("/elsewhere/x.wav", mode: "referenced", external: true).utf8).write(to: manifest)
        #expect(try ProjectManifest.read(manifest)["mode"]?.text == "referenced")
    }

    @Test func companionsPreferExactNamesAndOfferAlternatives() throws {
        let folder = try scratch()
        for name in ["Song.wav", "Song.png", "song!.jpg", "Song.md", "SONG.txt", "01 Song_(Vocals).wav", "other Song_(Vocals).wav"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        let found = TrackDiscovery.resolve(folder.appendingPathComponent("Song.wav").path)
        #expect(found.cover?.hasSuffix("/Song.png") == true)
        #expect(found.lyrics == nil)
        #expect(found.alternatives["lyrics"]?.count == 2)
        #expect(found.vocals?.hasSuffix("01 Song_(Vocals).wav") == true)
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func helperReportsExitTimeoutAndCancellation() async throws {
        let shell = URL(fileURLWithPath: "/bin/sh")
        let ok = try await HelperProcess(shell, ["-c", "printf done; echo warn >&2"], captureOutput: true).run()
        #expect(String(decoding: ok.output, as: UTF8.self) == "done" && ok.errorTail == "warn")
        await #expect { try await HelperProcess(shell, ["-c", "echo broken >&2; exit 3"]).run() } throws: {
            ($0 as? HelperProcess.Failure)?.kind == .exit(3) && $0.localizedDescription.contains("broken")
        }
        await #expect { try await HelperProcess(shell, ["-c", "exec sleep 30"], timeout: 0.3).run() } throws: {
            ($0 as? HelperProcess.Failure)?.kind == .timeout
        }
        let started = Date()
        let task = Task { try await HelperProcess(shell, ["-c", "exec sleep 30"]).run() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect { try await task.value } throws: { ($0 as? HelperProcess.Failure)?.kind == .cancelled }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    #if os(Windows)
    @Test func helperReportsExitTimeoutAndCancellationOnWindows() async throws {
        let system = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:/Windows") + "/System32")
        let shell = system.appendingPathComponent("cmd.exe"), ping = system.appendingPathComponent("ping.exe"), wait = ["-n", "30", "127.0.0.1"]
        let ok = try await HelperProcess(shell, ["/c", "echo done"], captureOutput: true).run()
        #expect(String(decoding: ok.output, as: UTF8.self) == "done\r\n")
        await #expect { try await HelperProcess(shell, ["/c", "exit 3"]).run() } throws: { ($0 as? HelperProcess.Failure)?.kind == .exit(3) }
        await #expect { try await HelperProcess(ping, wait, timeout: 0.3).run() } throws: { ($0 as? HelperProcess.Failure)?.kind == .timeout }
        let started = Date(), task = Task { try await HelperProcess(ping, wait).run() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect { try await task.value } throws: { ($0 as? HelperProcess.Failure)?.kind == .cancelled }
        #expect(Date().timeIntervalSince(started) < 5)
    }
    #endif

    #if os(macOS)
    /// Linux's Foundation waits for everything a helper started. Protoke's own helpers start nothing.
    @Test func aChildThatKeepsThePipeOpenDoesNotHoldUpTheAnswer() async throws {
        let started = Date()
        let done = try await HelperProcess(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 60 & printf done; echo warn >&2"], captureOutput: true).run()
        #expect(String(decoding: done.output, as: UTF8.self) == "done" && done.errorTail == "warn")
        #expect(Date().timeIntervalSince(started) < 30)
    }
    #endif

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func qualificationExplainsWhatIsMissing() throws {
        let folder = try scratch()
        let none = AcousticQualification(helper: nil, models: folder, espeak: nil).check()
        #expect(none == .unavailable("The native acoustic helper is not installed with this build."))
        let shell = URL(fileURLWithPath: "/bin/sh")
        let noModels = AcousticQualification(helper: shell, models: folder, espeak: shell).check()
        #expect(noModels == .unavailable("The qualified acoustic models are not installed."))
    }

    /// The licensed profile is chosen by name, needs its own seal and always carries its own thresholds.
    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func theLicensedAcousticProfileIsOptInAndSealedApart() throws {
        let root = try scratch(), shell = URL(fileURLWithPath: "/bin/sh")
        let usual = AcousticQualification.defaultModels(environment: ["PROTOKE_E24_MODELS": root.path])
        let chosen = AcousticQualification.defaultModels(environment: ["PROTOKE_E24_MODELS": root.path, "PROTOKE_ACOUSTIC_PROFILE": "licensed"])
        #expect(usual.lastPathComponent == "acoustic-pilot-e24" && chosen.lastPathComponent == "acoustic-licensed-e36")
        #expect(AcousticQualification.defaultModels(environment: ["PROTOKE_E24_MODELS": root.path, "PROTOKE_ACOUSTIC_PROFILE": "other"]) == usual)
        for folder in [usual, chosen] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["e9-e10.json", "ownership.json", "decision.json"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        }
        func seal(_ folder: URL, _ schema: String, _ names: [String: String], _ checks: String) throws {
            let sums = try names.mapValues { try FileIdentity.sha256(of: folder.appendingPathComponent($0)) }.merging(["helper": FileIdentity.sha256(of: shell.resolvingSymlinksInPath()), "espeak": FileIdentity.sha256(of: shell.resolvingSymlinksInPath())]) { a, _ in a }
            let identities = sums.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",")
            try Data("{\"schema\":\"\(schema)\",\"projection\":\"protoke.e24.native-projection/1\",\"policy\":\"E22-strict-additive\",\(checks),\"identities\":{\(identities)},\"profiles\":[]}".utf8).write(to: folder.appendingPathComponent("qualification.json"))
        }
        func ready(_ folder: URL) -> Bool { if case .qualified = AcousticQualification(helper: shell, models: folder, espeak: shell).check() { true } else { false } }
        let two = ["spectral": "e9-e10.json", "ownership": "ownership.json"], three = two.merging(["decision": "decision.json"]) { a, _ in a }
        try seal(usual, "protoke.e24.qualification/1", two, "\"archiveParity\":true,\"freshAudioParity\":true")
        try seal(chosen, "protoke.e36.qualification/1", three, "\"referenceParity\":true")
        #expect(ready(usual) && ready(chosen))
        #expect(AcousticQualification(helper: shell, models: usual, espeak: shell).decision == nil && AcousticQualification(helper: shell, models: chosen, espeak: shell).decision != nil)
        try Data("changed".utf8).write(to: chosen.appendingPathComponent("decision.json"))
        #expect(!ready(chosen))
        try seal(chosen, "protoke.e24.qualification/1", three, "\"archiveParity\":true,\"freshAudioParity\":true")
        #expect(!ready(chosen))
    }
}
