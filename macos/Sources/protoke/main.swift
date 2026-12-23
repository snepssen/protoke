import CPlatform
import Foundation
import ProtokeAudio
import ProtokeBackend
import ProtokeCharacter
import ProtokeCore
import ProtokeDirector
import ProtokeProject
import ProtokeOnnx
import ProtokeRecognition
import ProtokeSeparation
import ProtokeStudio
import ProtokeVoice

// `protoke`: native project and discovery commands that need no Python.
// Output is JSON in the shapes the studio service already uses, so any
// client (SwiftUI, GTK, WPF, scripts) can call it as a stable interface.

func request(_ path: String) throws -> Data {
    path == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(fileURLWithPath: path))
}

let usage = """
usage: protoke project inspect MANIFEST [--verify]
       protoke project open MANIFEST
       protoke project create REQUEST.json|-
       protoke project relink MANIFEST ASSET FILE
       protoke assets AUDIO...
       protoke scan FOLDER
       protoke acoustic-status [--helper PATH] [--models DIR]
       protoke director plan|compile REQUEST.json|-
       protoke character visor|flat REQUEST.json|-
       protoke audio info FILE
       protoke audio decode --rate HZ [--format f32|s16|voice] [--seconds N] FILE OUTPUT|-
         mono, little-endian; `voice` is f32 limited to the vocal range
       protoke voice measure [--isolated] FILE
       protoke voice tempo [--seconds N] FILE
       protoke voice evidence|shared REQUEST.json|-
       protoke models list
       protoke models status|verify|remove [--root DIR] ID...
       protoke models install [--root DIR] [--attached] ID
         --attached stops when standard input closes, so it ends with its caller
       protoke studio OPERATION [BODY.json|-]
         one studio operation without Python, such as api/defaults or api/face/presets
       protoke studio --serve
         a whole session: requests on standard input, one JSON object on each line
       protoke runtime
       protoke recognise --model DIR [--library ONNXRUNTIME] SAMPLES|-
         SAMPLES are raw 32-bit little-endian floats, mono, 16 kHz
       protoke separate --model FILE [--library ONNXRUNTIME] [--accompaniment OUTPUT.wav] --vocals OUTPUT.wav AUDIO
"""

func emit(_ value: OrderedJSON) {
    FileHandle.standardOutput.write(value.serialized())
    FileHandle.standardOutput.write(Data("\n".utf8))
}

func fail(_ message: String, code: Int32 = 2) -> Never {
    emit(.object([("error", .string(message))]))
    exit(code)
}

@MainActor func option(_ flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

func strings(_ values: [String]) -> OrderedJSON { .array(values.map(OrderedJSON.string)) }

func optional(_ value: String?) -> OrderedJSON { value.map(OrderedJSON.string) ?? .null }

protoke_ignore_broken_pipes()
protoke_binary_streams()
var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail(usage) }
arguments.removeFirst()

do {
    switch command {
    case "project":
        guard arguments.count >= 2 else { fail(usage) }
        if arguments[0] == "create" {
            emit(.object([("manifest", .string(try ProjectWriter.create(OrderedJSON.parse(try request(arguments[1]))).path))]))
            break
        }
        let manifest = URL(fileURLWithPath: arguments[1])
        switch arguments[0] {
        case "inspect":
            let (_, issues) = try ProjectManifest.inspect(manifest, verify: arguments.contains("--verify"))
            emit(.object([("issues", .array(issues.map { .object([("asset", .string($0.asset)), ("status", .string($0.status))]) }))]))
            exit(issues.isEmpty ? 0 : 1)
        case "open":
            let opened = try ProjectManifest.openTrack(manifest)
            emit(.object([
                ("assets", .object(ProjectManifest.openedAssets.compactMap { key in opened.assets[key].map { (key, .string($0)) } })),
                ("settings", opened.settings), ("stems", .array(opened.stems)),
            ]))
        case "relink":
            guard arguments.count == 4 else { fail(usage) }
            try ProjectWriter.relink(manifest, asset: arguments[2], to: arguments[3])
            emit(.object([("relinked", .string(arguments[2]))]))
        default: fail(usage)
        }
    case "song":
        guard arguments.count == 1 else { fail(usage) }
        let context = await StudioEnvironment(executables: nil).songContext()
        for question in try PyValue.parse(try request(arguments[0])).listValue ?? [] {
            FileHandle.standardOutput.write(SongRequests.answer(question, context).dumped())
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    case "director":
        guard arguments.count == 2, ["plan", "compile"].contains(arguments[0]) else { fail(usage) }
        let question = try PyValue.parse(try request(arguments[1]))
        let answer = try arguments[0] == "plan" ? DirectorRequest.run(question) : DirectorRequest.compile(question)
        FileHandle.standardOutput.write(PyValue.dict(answer).dumped())
        FileHandle.standardOutput.write(Data("\n".utf8))
    case "character":
        guard arguments.count == 2, ["visor", "flat"].contains(arguments[0]) else { fail(usage) }
        let question = try request(arguments[1])
        FileHandle.standardOutput.write(try arguments[0] == "visor" ? VisorMotion.answer(question) : VisorMotion.flat(question))
    case "audio":
        guard arguments.count >= 2 else { fail(usage) }
        if arguments[0] == "info" {
            let info = try AudioDecoder.info(URL(fileURLWithPath: arguments[1]))
            emit(.object([("sampleRate", .number(String(info.rate))), ("channels", .number(String(info.channels))), ("frames", .number(String(info.frames))),
                          ("lossless", .bool(info.lossless))]))
            break
        }
        guard arguments[0] == "decode", arguments.count >= 5, let rate = option("--rate").flatMap(Int.init) else { fail(usage) }
        let source = URL(fileURLWithPath: arguments[arguments.count - 2]), destination = arguments[arguments.count - 1]
        let seconds = option("--seconds").flatMap(Double.init)
        let samples: Data
        switch option("--format") ?? "f32" {
        case "f32": samples = try AudioDecoder.floats(source, rate: rate, seconds: seconds).withUnsafeBytes { Data($0) }
        case "voice": samples = try AudioDecoder.voiceBand(source, rate: rate, seconds: seconds).withUnsafeBytes { Data($0) }
        case "s16": samples = try AudioDecoder.integers(source, rate: rate, seconds: seconds).withUnsafeBytes { Data($0) }
        default: fail(usage)
        }
        if destination == "-" { try FileHandle.standardOutput.write(contentsOf: samples) }
        else { try samples.write(to: URL(fileURLWithPath: destination)) }
    case "voice":
        guard arguments.count >= 2, let source = arguments.last else { fail(usage) }
        let answer: Data
        switch arguments[0] {
        case "measure": answer = try VoiceRequest.measure(URL(fileURLWithPath: source), isolated: arguments.contains("--isolated"))
        case "tempo": answer = try VoiceRequest.tempo(URL(fileURLWithPath: source), seconds: option("--seconds").flatMap(Double.init) ?? 90)
        case "evidence": answer = try VoiceRequest.evidence(try request(source))
        case "shared": answer = try VoiceRequest.shared(try request(source))
        default: fail(usage)
        }
        FileHandle.standardOutput.write(answer)
    case "recognise":
        guard let model = option("--model"), arguments.count >= 3, let source = arguments.last else { fail(usage) }
        guard let library = option("--library").map(URL.init(fileURLWithPath:)) ?? OnnxRuntime.library(besides: Bundle.main.executableURL) else {
            fail("This build has no ONNX Runtime library.", code: 1)
        }
        let data = try request(source)
        guard !data.isEmpty, data.count % 4 == 0 else { fail("The samples must be 32-bit floats.", code: 1) }
        let samples = data.withUnsafeBytes { bytes in
            (0..<bytes.count / 4).map { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        // Progress goes to stderr, one `progress:FRACTION MESSAGE` per line.
        func report(_ fraction: Double, _ message: String) { FileHandle.standardError.write(Data("progress:\(fraction) \(message)\n".utf8)) }
        report(0.06, "Loading the speech model")
        let engine = try Parakeet(model: URL(fileURLWithPath: model), library: library)
        let words = try engine.transcribe(samples, progress: report)
        emit(.object([("runtime", .string(engine.runtimeVersion)), ("words", .array(words.map {
            .object([("text", .string($0.text)), ("start", .double($0.start)), ("end", .double($0.end))])
        }))]))
    case "separate":
        guard let model = option("--model"), let voice = option("--vocals"), arguments.count >= 5, let source = arguments.last else { fail(usage) }
        guard let library = option("--library").map(URL.init(fileURLWithPath:)) ?? OnnxRuntime.library(besides: Bundle.main.executableURL) else {
            fail("This build has no ONNX Runtime library.", code: 1)
        }
        func report(_ fraction: Double, _ message: String) { FileHandle.standardError.write(Data("progress:\(fraction) \(message)\n".utf8)) }
        report(0.02, "Loading the separation model")
        let audio = try AudioDecoder.stereo(URL(fileURLWithPath: source), rate: VoiceSeparator.rate)
        let separator = try VoiceSeparator(model: URL(fileURLWithPath: model), library: library)
        let parts = try separator.separate(left: audio.left, right: audio.right, progress: report)
        try WaveFile.write(parts.voice, rate: VoiceSeparator.rate, to: URL(fileURLWithPath: voice))
        if let other = option("--accompaniment") { try WaveFile.write(parts.accompaniment, rate: VoiceSeparator.rate, to: URL(fileURLWithPath: other)) }
        emit(.object([("runtime", .string(separator.runtimeVersion)), ("sampleRate", .number(String(VoiceSeparator.rate))), ("frames", .number(String(audio.left.count)))]))
    case "studio":
        // The same code the app runs, in the service's answers. Exit code 3
        // means that Python still does this, 1 that it was tried and failed.
        guard let path = arguments.first else { fail(usage) }
        let serves = path == "--serve"
        let body = arguments.count > 1 ? try JSONDecoder().decode(StudioSettings.self, from: try request(arguments[1])) : nil
        let folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        let place = StudioEnvironment(executables: folder)
        let backend = NativeBackend(place, resources: folder?.deletingLastPathComponent().appendingPathComponent("Resources"),
                                    session: path.hasPrefix("api/diagnostics"))
        if serves {
            await Server(StudioClient(native: backend, legacy: nil)).run { await backend.close() }
            break
        }
        do {
            var answer = try await StudioClient(native: backend, legacy: nil).data(path, body)
            // A download or a check goes on in the background; this waits for its end.
            if let name = body?["component"]?.text, ["api/studio/component-setup", "api/studio/component-check"].contains(path) {
                while let row = try JSONDecoder().decode(StudioSettings.self, from: await backend.perform(.componentStatus, path: "", nil))[name]?.fields,
                      row["running"]?.flag == true { try await Task.sleep(for: .milliseconds(200)) }
                let rows = try OrderedJSON.parse(try await backend.perform(.componentStatus, path: "", nil))
                answer = (rows[name] ?? .null).serialized()
            }
            await backend.close()
            FileHandle.standardOutput.write(answer + Data("\n".utf8))
        } catch let absent as StudioUnavailable {
            await backend.close()
            fail(absent.localizedDescription, code: 3)
        } catch {
            await backend.close()
            fail(error.localizedDescription, code: 1)
        }
    case "models":
        guard let action = arguments.first else { fail(usage) }
        arguments.removeFirst()
        var root: URL?
        if let flag = arguments.firstIndex(of: "--root") {
            // Without a folder this must not fall back to the person's own models.
            guard let named = option("--root"), !named.isEmpty, !named.hasPrefix("--") else { fail(usage) }
            root = URL(fileURLWithPath: named)
            arguments.removeSubrange(flag...flag + 1)
        }
        let store = ModelStore(root: root)
        let attached = arguments.contains("--attached")
        arguments.removeAll { $0 == "--attached" }
        let models = try arguments.map { id in
            guard let model = ModelCatalogue.all.first(where: { $0.id == id }) else { throw ModelStore.Failure("There is no model named \(id).") }
            return model
        }
        func number(_ value: Int64) -> OrderedJSON { .number(String(value)) }
        func row(_ status: ModelStore.Status) -> OrderedJSON {
            .object([("id", .string(status.model.id)), ("state", .string(status.state.rawValue)), ("folder", .string(status.folder.path)),
                     ("verified", .bool(status.verified)), ("bytes", number(status.model.bytes)),
                     ("ownDamaged", .bool(status.ownDamaged)), ("removable", number(status.removable)), ("partial", number(status.partial))])
        }
        switch action {
        case "list":
            emit(.object([("models", .array(ModelCatalogue.all.map { model in
                .object([("id", .string(model.id)), ("title", .string(model.title)), ("repository", .string(model.repository)),
                         ("revision", .string(model.revision)), ("licence", .string(model.licence)), ("files", .array(model.files.map {
                             .object([("name", .string($0.name)), ("size", number($0.size)), ("sha256", .string($0.sha256)),
                                      ("address", (try? store.address(model, $0)).map { .string($0.absoluteString) } ?? .null)])
                         }))])
            }))]))
        case "status": emit(.object([("models", .array((models.isEmpty ? ModelCatalogue.all : models).map { row(store.status($0)) }))]))
        case "verify": emit(.object([("models", .array(try models.map { row(try store.verify($0, again: true)) }))]))
        case "remove": emit(.object([("models", .array(try models.map { row(try store.remove($0)) }))]))
        case "install":
            guard models.count == 1, let model = models.first else { fail(usage) }
            if attached {
                // What arrived is already on disk, so stopping needs no clean-up.
                Thread.detachNewThread {
                    while !FileHandle.standardInput.availableData.isEmpty {}
                    exit(130)
                }
            }
            let report = InstallReport(model)
            emit(.object([("models", .array([row(try await store.install(model) { report.arrived($0) })]))]))
        default: fail(usage)
        }
    case "runtime":
        let library = OnnxRuntime.library(besides: Bundle.main.executableURL)
        let found = library.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        emit(.object([("found", .bool(found)), ("version", optional(library.flatMap { try? OnnxRuntime(library: $0).version }))]))
    case "assets":
        emit(.object([("items", .array(try arguments.map { try TrackDiscovery.assets(for: $0).json }))]))
    case "scan":
        guard let folder = arguments.first else { fail(usage) }
        let (paths, project) = try TrackDiscovery.scanFolder(folder)
        emit(.object([("paths", strings(paths)), ("project", optional(project?.path))]))
    case "acoustic-status":
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("protokepilot")
        let qualification = AcousticQualification(
            helper: option("--helper").map(URL.init(fileURLWithPath:)) ?? (ProcessInfo.processInfo.environment["PROTOKE_E23_CLI"].map(URL.init(fileURLWithPath:)) ?? beside),
            models: option("--models").map(URL.init(fileURLWithPath:)) ?? AcousticQualification.defaultModels(),
            espeak: AcousticQualification.locate("espeak-ng"))
        switch qualification.check() {
        case .qualified(let identities, let profiles):
            emit(.object([("ready", .bool(true)), ("identities", .object(identities.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) })),
                          ("profiles", .array(profiles))]))
        case .unavailable(let reason):
            emit(.object([("ready", .bool(false)), ("detail", .string(reason))]))
            exit(1)
        }
    default: fail(usage)
    }
} catch {
    fail(error.localizedDescription, code: 1)
}
