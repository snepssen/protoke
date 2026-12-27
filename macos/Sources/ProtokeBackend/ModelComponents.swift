import Foundation
import ProtokeCore
import ProtokeOnnx
import ProtokeProject

/// `components.py`: the recognition parts Settings installs, checks and
/// removes. The model store does the work in this process.
actor ModelComponents {
    enum Name: String, CaseIterable { case speech, speechBackup, acoustic, separation, soundTiming }

    /// One setup or check. Progress arrives from the download's own thread.
    private final class Job: @unchecked Sendable {
        struct State {
            var running = true, log: [String] = [], error: String?, note: String?, progress: Double?, message: String?
        }
        private let lock = NSLock()
        private var state = State()
        var task: Task<Void, Never>?
        var now: State { lock.withLock { state } }
        func update(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }
        func log(_ line: String) { update { $0.log.append(line) } }
    }

    private let environment: StudioEnvironment
    private let reports: ToolReports
    private let catalogue: OrderedJSON
    private var jobs: [Name: Job] = [:]
    nonisolated let store: ModelStore

    init(_ environment: StudioEnvironment, _ reports: ToolReports, catalogue: OrderedJSON) {
        self.environment = environment
        self.reports = reports
        self.catalogue = catalogue
        store = ModelStore(environment: environment.variables)
    }

    // MARK: What can run

    static var speechModel: PinnedModel { StudioEnvironment.isAppleSilicon ? ModelCatalogue.speechMLX : ModelCatalogue.speechONNX }

    private static func models(_ name: Name) -> [PinnedModel] {
        switch name {
        case .speech: [speechModel]
        case .speechBackup: [ModelCatalogue.speechONNX]
        case .acoustic: [ModelCatalogue.phonemes, ModelCatalogue.musicLyrics]
        case .separation: [ModelCatalogue.separation]
        case .soundTiming: [ModelCatalogue.wordSounds]
        }
    }

    /// `protokehear` beside Protoke's own tool.
    nonisolated var hearing: URL? {
        environment.tool("PROTOKE_DIRECTOR_CLI")
            .map { $0.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("protokehear") }
            .flatMap { StudioEnvironment.isProgram($0) ? $0 : nil }
    }

    /// The ONNX Runtime library Protoke's tool would open.
    nonisolated var onnxLibrary: URL? {
        environment.tool("PROTOKE_DIRECTOR_CLI").flatMap { OnnxRuntime.library(besides: $0, environment: environment.variables) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// The MLX release, when it runs on this computer. Its first start compiles shaders.
    func mlxVersion() async -> String? {
        let report = await reports.report(hearing, ["runtime"], timeout: 60)
        let version = report?["found"]?.flag == true ? report?["version"]?.text : nil
        if StudioEnvironment.isAppleSilicon { speechRuns.value = version != nil }
        return version
    }

    func onnxVersion() async -> String? {
        guard onnxLibrary != nil else { return nil }
        let version = await reports.report(environment.tool("PROTOKE_DIRECTOR_CLI"), ["runtime"], timeout: 10)?["version"]?.text
        if !StudioEnvironment.isAppleSilicon { speechRuns.value = version != nil }
        return version
    }

    /// What the last look at the bundled recogniser said. The window asks at start-up.
    private final class Known: @unchecked Sendable {
        private let lock = NSLock()
        private var known: Bool?
        var value: Bool? {
            get { lock.withLock { known } }
            set { lock.withLock { known = newValue } }
        }
    }
    private nonisolated let speechRuns = Known()

    /// Whether this backend can set the component up without Python. A
    /// recogniser that is here but does not run here leaves it to Python.
    nonisolated func canSetUp(_ name: Name) -> Bool {
        switch name {
        case .speech: (StudioEnvironment.isAppleSilicon ? hearing != nil : onnxLibrary != nil) && speechRuns.value != false
        case .speechBackup, .acoustic, .soundTiming: true
        case .separation: onnxLibrary != nil
        }
    }

    // MARK: Status

    func offered() async -> [Name] {
        let backup = StudioEnvironment.isAppleSilicon ? await onnxVersion() != nil : false
        return Name.allCases.filter { $0 == .speechBackup ? backup : $0 != .soundTiming || offersSoundTiming }
    }

    /// Only the Mac app has the helper, and a model that is neither here nor to be had is not worth a row.
    nonisolated var offersSoundTiming: Bool {
        #if os(macOS)
        let found = store.status(ModelCatalogue.wordSounds)
        return store.isOffered(ModelCatalogue.wordSounds) || found.state != .absent || found.removable > 0
        #else
        return false
        #endif
    }

    /// What still keeps experimental sound timing from running, in words for the person, or nil.
    nonisolated func soundTimingNeeds() -> String? {
        switch store.status(ModelCatalogue.wordSounds).state {
        case .absent: return "Its model is not installed. Set it up in Settings."
        case .damaged: return "Its model is damaged. Set it up again in Settings."
        case .ready: break
        }
        guard environment.tool("PROTOKE_PHONETIC_CLI") != nil else { return "This build cannot time sounds." }
        guard store.status(ModelCatalogue.phonemes).state == .ready, AcousticQualification.locate("espeak-ng", environment: environment.variables) != nil else {
            return "It also needs Acoustic recognition. Set that up in Settings."
        }
        return nil
    }

    func status(_ name: Name) async -> OrderedJSON {
        let job = jobs[name]?.now, stored = Self.models(name).map(store.status)
        func text(_ value: String?) -> OrderedJSON { value.map(OrderedJSON.string) ?? .null }
        return .object(await facts(name) + [
            ("running", .bool(job?.running ?? false)), ("log", .array((job?.log ?? []).suffix(12).map(OrderedJSON.string))),
            ("error", text(job?.error)), ("note", text(job?.note)),
            ("progress", (job?.progress).map(OrderedJSON.double) ?? .null), ("message", text(job?.message)),
            ("canCheck", .bool(!stored.isEmpty)),
            ("removable", .integer(Int(stored.reduce(0) { $0 + $1.removable }))),
            ("partial", .integer(Int(stored.reduce(0) { $0 + $1.partial }))),
        ])
    }

    private func facts(_ name: Name) async -> [(String, OrderedJSON)] {
        switch name {
        case .speech:
            let apple = StudioEnvironment.isAppleSilicon
            let bundled = apple ? await mlxVersion() != nil : await onnxVersion() != nil
            let runtime = bundled || environment.packages.has(apple ? "parakeet_mlx" : "onnx_asr")
            return speech(Self.speechModel, engine: apple ? "Parakeet (MLX)" : "Parakeet (ONNX)", runtime: runtime)
                + [("restartNeeded", .bool(runtime && !bundled && runsElsewhere))]
        case .speechBackup:
            return speech(ModelCatalogue.speechONNX, engine: "Parakeet (ONNX)", runtime: await onnxVersion() != nil)
        case .acoustic:
            let phonemes = isWhole(ModelCatalogue.phonemes), music = isWhole(ModelCatalogue.musicLyrics)
            let espeak = AcousticQualification.locate("espeak-ng", environment: environment.variables)
            let aligner = environment.tool("PROTOKE_PHONETIC_CLI")
            let answer = environment.which("espeak-ng") == nil ? nil : await reports.answer(aligner, ["ipa-runtime"], timeout: 5)
            let analyser = answer.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "available" } ?? false
            let runtime = await alignmentRuntime()?["version"]?.text != nil
            let manager = packageManager()
            return [("ready", .bool(phonemes && analyser && espeak != nil && music && runtime)),
                    ("model", .bool(phonemes)), ("analyser", .bool(analyser)), ("musicModel", .bool(music)), ("musicRuntime", .bool(runtime)),
                    ("musicRevision", .string(ModelCatalogue.musicLyrics.revision)), ("musicFolder", .string(store.own(ModelCatalogue.musicLyrics).path)),
                    ("analyserBundled", .bool(aligner != nil)), ("espeak", espeak.map { .string($0.path) } ?? .null),
                    ("espeakInstallable", .bool(manager?.asksForRights == false)),
                    ("espeakCommand", .string(manager.map { ($0.command + ["espeak-ng"]).joined(separator: " ") } ?? "")),
                    ("revision", .string(ModelCatalogue.phonemes.revision)), ("modelFolder", .string(store.own(ModelCatalogue.phonemes).path))]
        case .soundTiming:
            let found = store.status(ModelCatalogue.wordSounds), needs = soundTimingNeeds()
            return [("ready", .bool(needs == nil)), ("model", .bool(found.state == .ready)), ("needs", needs.map(OrderedJSON.string) ?? .null),
                    ("version", .string(ModelCatalogue.wordSounds.revision)), ("modelFolder", .string(found.folder.path)), ("licence", .string(ModelCatalogue.wordSounds.licence))]
        case .separation:
            let runtime = await onnxVersion() != nil, found = store.status(ModelCatalogue.separation), model = found.state == .ready
            // Demucs, the quicker choice, is still made of Python packages.
            let others = environment.packages.has("audio_separator") || environment.packages.has("demucs")
            return [("ready", .bool(runtime && model)), ("runtime", .bool(runtime)), ("model", .bool(model)),
                    ("models", .array(ModelCatalogue.separation.files.map { .string($0.name) })), ("modelFolder", .string(found.folder.path)),
                    ("licence", .string(ModelCatalogue.separation.licence)), ("demucs", .bool(others && !environment.nativeOnly))]
        }
    }

    /// Packages were installed for another interpreter than the service runs on.
    private var runsElsewhere: Bool { environment.python?.resolved != environment.packages.resolved }

    private func speech(_ model: PinnedModel, engine: String, runtime: Bool) -> [(String, OrderedJSON)] {
        let found = store.status(model), ready = found.state == .ready
        return [("ready", .bool(runtime && ready)), ("runtime", .bool(runtime)), ("model", .bool(ready)), ("engine", .string(engine)),
                ("modelRepository", .string(model.repository)), ("modelFolder", .string(found.folder.path))]
    }

    /// Checksums are read once per file and remembered.
    private func isWhole(_ model: PinnedModel) -> Bool { (try? store.verify(model))?.state == .ready }

    func alignmentRuntime() async -> OrderedJSON? {
        await reports.report(environment.tool("PROTOKE_PHONETIC_CLI"), ["runtime"], timeout: 10)
    }

    /// `stage_health.model_state`.
    func modelState(_ model: PinnedModel) -> String {
        if isWhole(model) { return "ready" }
        let present = store.folders(model).contains { folder in model.files.contains { TrackDiscovery.isFile(folder.appendingPathComponent($0.name).path) } }
        return present ? "model-incompatible" : "model-absent"
    }

    // MARK: Setting up, checking, removing

    func start(_ name: Name, checking: Bool) async -> OrderedJSON {
        if jobs[name]?.now.running != true {
            let job = Job()
            jobs[name] = job
            job.task = Task {
                do {
                    if checking { let note = try self.check(name, job); job.update { $0.note = note } } else { try await self.setUp(name, job) }
                    job.log("Ready")
                } catch {
                    let stopped = Task.isCancelled
                    job.update {
                        if stopped { $0.note = "Stopped. What arrived is kept, and Set Up continues from there." } else { $0.error = error.localizedDescription }
                    }
                }
                await self.reports.forget()
                job.update { $0.running = false; $0.progress = nil }
            }
        }
        return await status(name)
    }

    func stop(_ name: Name) async -> OrderedJSON {
        // Only a download: package managers are left to finish.
        if let job = jobs[name], job.now.progress != nil { job.task?.cancel() }
        return await status(name)
    }

    func remove(_ name: Name) async throws -> OrderedJSON {
        guard !Self.models(name).isEmpty else { throw StudioAPI.Failure.request("Protoke has no files of its own to remove here.") }
        guard jobs[name]?.now.running != true else { throw StudioAPI.Failure.request("Wait for the setup to finish, or stop it first.") }
        for model in Self.models(name) { try store.remove(model) }
        jobs[name] = nil
        return await status(name)
    }

    private nonisolated func check(_ name: Name, _ job: Job) throws -> String {
        guard !Self.models(name).isEmpty else { throw StudioAPI.Failure.request("This Protoke build cannot check these files.") }
        job.log("Reading the model files")
        let rows = try Self.models(name).map { try store.verify($0, again: true) }
        if rows.contains(where: { $0.state == .damaged }) { throw StudioAPI.Failure.request("A model file is damaged. Press Set Up to replace it.") }
        if rows.contains(where: { $0.state == .absent }) { throw StudioAPI.Failure.request("A model file is missing. Press Set Up to install it.") }
        return rows.contains(where: \.ownDamaged)
            ? "Protoke's own copy is damaged, and a good copy that other programs share is used instead. Remove Downloaded Files frees the space of the damaged one."
            : "Every model file matches its checksum."
    }

    private nonisolated func setUp(_ name: Name, _ job: Job) async throws {
        switch name {
        case .speech:
            let runs = StudioEnvironment.isAppleSilicon ? await mlxVersion() != nil : await onnxVersion() != nil
            guard runs else { throw StudioAPI.Failure.request("The speech recogniser in this build does not run on this computer.") }
            job.log("Speech recognition runtime already installed")
            if store.status(Self.speechModel).state == .ready { job.log("Speech model already downloaded") } else {
                try await install(Self.speechModel, job, "Downloading and verifying the speech model")
            }
        case .speechBackup:
            try await install(ModelCatalogue.speechONNX, job, "Downloading and verifying the speech model")
        case .acoustic:
            // Before the models: 900 MB are of no use without the analyser.
            if await alignmentRuntime()?["version"]?.text == nil {
                throw StudioAPI.Failure.request("This Protoke build has no native acoustic analyser. Word timing from speech recognition remains available.")
            }
            // The most useful part comes first: word timing needs only the music model, whatever happens to the rest.
            if await isWhole(ModelCatalogue.musicLyrics) { job.log("Music-lyrics model already downloaded") } else {
                let size = catalogue["musicModelMB"]?.double.map { String(Int($0)) } ?? "588"
                try await install(ModelCatalogue.musicLyrics, job, "Downloading and verifying the \(size) MB music-lyrics model")
            }
            if await isWhole(ModelCatalogue.phonemes) { job.log("Phoneme model already downloaded") } else {
                try await install(ModelCatalogue.phonemes, job, "Downloading and verifying the 318 MB phoneme model")
            }
            try await installESpeak(job)
        case .soundTiming:
            // Small, and of use as soon as the rest is there, so it does not wait for it.
            if await isWhole(ModelCatalogue.wordSounds) { job.log("Sound timing model already installed") } else {
                try await install(ModelCatalogue.wordSounds, job, "Downloading and verifying the sound timing model")
            }
        case .separation:
            guard await onnxVersion() != nil else { throw StudioAPI.Failure.request("This build cannot separate voices. Supplied stems and the full mix work without it.") }
            try await install(ModelCatalogue.separation, job, "Downloading and verifying the 67 MB separation model")
        }
    }

    private nonisolated func install(_ model: PinnedModel, _ job: Job, _ line: String) async throws {
        job.log(line)
        job.update { $0.progress = 0; $0.message = nil }
        defer { job.update { $0.progress = nil } }
        try await store.install(model) { bytes in
            job.update {
                $0.progress = Double(bytes) / Double(max(1, model.bytes))
                $0.message = "Downloading the \(model.title) · \(Self.size(bytes)) of \(Self.size(model.bytes))"
            }
        }
    }

    private static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1e9) : bytes >= 10_000_000 ? "\(bytes / 1_000_000) MB" : String(format: "%.1f MB", Double(bytes) / 1e6)
    }

    // MARK: eSpeak NG, which stays a program of its own

    private struct PackageManager { let program: String, command: [String], asksForRights: Bool }

    private nonisolated func packageManager() -> PackageManager? {
        let known: [PackageManager] = [
            .init(program: "brew", command: ["brew", "install"], asksForRights: false),
            .init(program: "apt-get", command: ["sudo", "apt-get", "install", "-y"], asksForRights: true),
            .init(program: "dnf", command: ["sudo", "dnf", "install", "-y"], asksForRights: true),
            .init(program: "pacman", command: ["sudo", "pacman", "-S", "--noconfirm"], asksForRights: true),
        ]
        return known.first { AcousticQualification.locate($0.program, environment: environment.variables) != nil }
    }

    private nonisolated func installESpeak(_ job: Job) async throws {
        if AcousticQualification.locate("espeak-ng", environment: environment.variables) != nil { return job.log("eSpeak NG already installed") }
        guard let manager = packageManager(), !manager.asksForRights,
              let program = AcousticQualification.locate(manager.program, environment: environment.variables) else {
            let models = "The models are installed, and word timing uses them. "
            guard let manager = packageManager() else {
                throw StudioAPI.Failure.request(models + "Sounds inside words also need eSpeak NG, which is not on this computer.")
            }
            throw StudioAPI.Failure.request(models + "Sounds inside words also need eSpeak NG. Install it with: \((manager.command + ["espeak-ng"]).joined(separator: " "))")
        }
        job.log("Installing eSpeak NG with Homebrew")
        _ = try await HelperProcess(program, Array(manager.command.dropFirst()) + ["espeak-ng"], environment: environment.variables, timeout: 3600).run()
    }
}
