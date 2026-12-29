import Foundation
import ProtokeCharacter
import ProtokeCore
import ProtokeDirector
import ProtokeProject
import ProtokeStudio

/// The studio: opening the window, Settings, face presets, export statistics,
/// models, diagnostics, and the songs of a queue. What it does not do is listed
/// in research/NATIVE_ORCHESTRATION.md. A developer can have a checkout's
/// Python service do that; without one it is reported as missing.
public final class NativeBackend: StudioBackend {
    public let implementation = StudioImplementation.native
    private let environment: StudioEnvironment
    private let peer: (any StudioPeer)?
    private let resources: URL?
    private let catalogue: OrderedJSON
    private let reports: ToolReports
    private let faces: FacePresets
    private let components: ModelComponents
    private let support: Result<SupportSession, any Error>
    private let work = WorkLog()
    private let queues = Queues()
    private let checks = CheckResults()
    private let usage: UsageStore

    /// - peer: the Python service, asked only while it is running anyway.
    /// - session: whether this run keeps a support log. A one-off command does not.
    public init(_ environment: StudioEnvironment, resources: URL? = nil, peer: (any StudioPeer)? = nil, session: Bool = true) {
        self.environment = environment
        self.resources = resources
        self.peer = peer
        // Written by scripts/studio_catalogue.py and parsed by the tests.
        catalogue = try! OrderedJSON.parse(Data(StudioCatalogue.json.utf8))
        reports = ToolReports(environment)
        faces = FacePresets(folder: environment.configuration, catalogue: catalogue)
        components = ModelComponents(environment, reports, catalogue: catalogue)
        let catalogue = catalogue
        support = Result {
            guard session else { throw StudioAPI.Failure.request("Diagnostics belong to a running studio.") }
            return try SupportSession(directory: Locations.diagnostics(environment: environment.variables), catalogue: catalogue)
        }
        usage = UsageStore(folder: environment.configuration)
    }

    /// What importing needs of a song's context.
    func importTools() async -> StudioContext { await environment.songContext(catalogue: catalogue, faces: faces, reports: reports) }

    /// Ends the support log. The app calls this when it quits.
    public func close() async {
        for queue in queues.removeAll() {
            queue.board.cancel()
            await queue.board.finish()
            await queue.close()
        }
        if case .success(let session) = support { await session.close() }
    }

    public func handles(_ operation: StudioOperation, path: String, _ body: StudioSettings?) -> Bool {
        // Without a service, a queue that is not here is nowhere. `song` says so.
        if environment.nativeOnly || queue(path, body) != nil, Self.songOperations.contains(operation) { return true }
        switch operation {
        case .prepare: return prepares(Self.value(body))
        default: return handlesAlone(operation, body)
        }
    }

    /// Songs are prepared here unless a developer's service can do more for them: separate with
    /// Demucs or use another recogniser. This queue does what it can and says what is missing.
    private func prepares(_ request: PyValue) -> Bool {
        if environment.nativeOnly { return true }
        var context = StudioContext(defaults: (try? catalogue["defaults"].map { try PyValue($0) })??.dictValue ?? PyDict(), face: { _ in .none }, clean: { $0 }, motion: { _ in 1 },
                                    cache: environment.cache.path, ffmpeg: nil)
        context.pilotAvailable = environment.tool("PROTOKE_E23_CLI") != nil
        context.wordSoundsAvailable = environment.wordSoundsModel != nil
        let service = [environment.python, environment.packages].compactMap { $0 }
        return SongQueue.isComplete(request, context, canRecognise: components.canRecognise,
                                    separation: (here: components.canSeparate, service: service.contains { $0.has("audio_separator") || $0.has("demucs") }))
    }

    private func handlesAlone(_ operation: StudioOperation, _ body: StudioSettings?) -> Bool {
        switch operation {
        case .defaults, .facePresets, .faceSave, .faceDelete, .facePreview, .analysisCapabilities, .renderCapabilities, .componentStatus,
             .acousticCache, .diagnostics, .diagnosticsSave, .diagnosticsRecover, .diagnosticsEvent, .diagnosticsFixture, .implementations,
             .assets, .expand, .statistics, .savePreset: true
        // Whoever sets a part up also knows how that goes, and stops it.
        case .componentSetup, .componentStop: component(body).map { !installedByPython($0) } ?? true
        case .componentCheck, .componentRemove: true
        default: false
        }
    }

    private func installedByPython(_ name: ModelComponents.Name) -> Bool {
        !environment.nativeOnly && !components.canSetUp(name)
    }

    private func component(_ body: StudioSettings?) -> ModelComponents.Name? { body?["component"]?.text.flatMap(ModelComponents.Name.init) }

    private static let songOperations: Set<StudioOperation> = [
        .jobStatus, .track, .cancel, .retryPrepare, .discard, .preview, .word, .wordFocus, .look, .director, .artwork,
        .presentation, .pilotPresentation, .timingSource, .projectSave, .automation, .render, .clip,
    ]

    /// The queue a request is about, when it was opened here.
    private func queue(_ path: String, _ body: StudioSettings?) -> SongQueue? {
        if let id = body?["jobId"]?.text { return queues[id] }
        let parts = path.split(separator: "/")          // api/status/JOB, api/studio/JOB/TRACK/track
        return parts.count == 3 && parts[1] == "status" || parts.count == 5 ? queues[String(parts[2])] : nil
    }

    static func value(_ body: StudioSettings?) -> PyValue { (try? PyValue(OrderedJSON(.object(body ?? [:])))) ?? .none }

    private func song(_ operation: StudioOperation, _ path: String, _ body: StudioSettings?) async throws -> Data {
        do {
            if operation == .prepare {
                let queue = try await SongQueue(Self.value(body), services)
                queues.add(queue)
                queue.prepare()
                return PyValue.dict(PyDict([("jobId", .str(queue.id))])).dumped()
            }
            guard let queue = queue(path, body) else { throw StudioAPI.Failure.request("This queue is unavailable.") }
            let parts = path.split(separator: "/").map(String.init)
            switch operation {
            case .jobStatus: return queue.board.answer.dumped()
            case .track: return try await queue.track(Int(parts[3]) ?? -1).dumped()
            case .discard: queues.remove(queue.id)
            default: break
            }
            // Stopping must not wait for what it stops.
            if operation == .cancel { queue.board.cancel(); return PyValue.dict(PyDict([("jobId", .str(queue.id))])).dumped() }
            return try await queue.perform(parts.last!, Self.value(body)).dumped()
        } catch let missing as NotYetNative { throw StudioUnavailable(operation, .notYetNativeHere(missing.localizedDescription)) }
    }

    private var services: StudioServices {
        let (environment, catalogue, faces, reports, components, support, work) = (environment, catalogue, faces, reports, components, support, work)
        let usage = usage
        return StudioServices(
            context: { [weak self] in
                var context = await environment.songContext(catalogue: catalogue, faces: faces, reports: reports)
                context.pilotAvailable = environment.tool("PROTOKE_E23_CLI") != nil
                context.wordSoundsAvailable = environment.wordSoundsModel != nil
                if let probe = await self?.rendering() {
                    let isMetal = probe["backend"]?.text == "metal"
                    if probe["ready"]?.flag != true { context.rendererProblem = probe["problem"]?.text ?? "The native renderer is unavailable." }
                    else if let tool = environment.tool(isMetal ? "PROTOKE_RENDER_CLI" : "PROTOKE_PORTABLE_RENDER") {
                        context.renderer = .init(tool: tool.path, isMetal: isMetal, encodes: isMetal && probe["directEncoding"]?.flag == true,
                                                 isSoftware: probe["renderer"]?["software"]?.flag == true)
                    }
                }
                return context
            },
            tools: { await components.preparationTools(environment) },
            savePreset: { name, settings in try await usage.savePreset(name, settings: settings) },
            event: { code, details in
                if case .success(let session) = support { await session.record(code, try? OrderedJSON.parse(PyValue.dict(details).dumped())) }
            },
            used: { work.count($0, by: $1) },
            savedProject: { Locations.rememberProject($0, environment: environment.variables) },
            exported: { settings, motions in try await usage.record(settings, effects: motions) })
    }

    public func media(_ job: String, _ track: Int, _ kind: String) -> URL? {
        queues[job]?.board.media(track, kind).map { URL(fileURLWithPath: $0) }
    }

    public func perform(_ operation: StudioOperation, path: String, _ body: StudioSettings?) async throws -> Data {
        let body = Paths.isWindows ? body?.mapValues(Self.normalised) : body
        if operation == .prepare || Self.songOperations.contains(operation) { return try await song(operation, path, body) }
        let answer = try await answer(operation, body ?? [:])
        if let part = Self.parts[operation] { work.count(part) }
        return answer.serialized()
    }

    /// A window on Windows sends `C:\Songs\One.wav`.
    static func normalised(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text):
            let path = Paths.normalised(text, windows: true)
            return .string(Paths.isAbsolute(path, windows: true) && !text.contains("\n") ? path : text)
        case .array(let items): return .array(items.map(normalised))
        case .object(let fields): return .object(fields.mapValues(normalised))
        default: return value
        }
    }

    private static let parts: [StudioOperation: String] = [
        .faceSave: "Face presets", .faceDelete: "Face presets", .statistics: "Export statistics", .savePreset: "Export statistics",
        .componentSetup: "Model management", .componentCheck: "Model management", .componentRemove: "Model management",
        .diagnostics: "Diagnostics", .diagnosticsSave: "Diagnostics",
    ]

    private func answer(_ operation: StudioOperation, _ body: StudioSettings) async throws -> OrderedJSON {
        func text(_ key: String) -> String { body[key]?.text ?? "" }
        switch operation {
        case .defaults: return await defaults()
        case .facePresets: return .object([("presets", await faces.catalogue())])
        case .faceSave:
            try await faces.save(text("name"), body["dials"].map(OrderedJSON.init) ?? .null)
            return .object([("presets", await faces.catalogue())])
        case .faceDelete:
            try await faces.delete(text("name"))
            return .object([("presets", await faces.catalogue())])
        case .facePreview: return try facePreview(body)
        case .statistics: return try await usage.snapshot()
        case .savePreset:
            try await usage.savePreset(body["name"]?.text, look: body["look"]?.text)
            return try await usage.snapshot()
        case .analysisCapabilities: return await analysis()
        case .renderCapabilities: return await rendering()
        case .componentStatus: return try await componentStatus()
        case .componentSetup, .componentCheck, .componentStop, .componentRemove: return try await change(operation, body)
        case .acousticCache: return try await evidenceCache(clear: body["clear"]?.flag == true)
        case .diagnostics: return try await diagnostics()
        case .diagnosticsSave:
            guard let path = body["path"]?.text, !path.isEmpty else { throw StudioAPI.Failure.request("Choose where to save the diagnostic bundle.") }
            try await session().save(body["snapshot"]?.text, to: path, description: body["confirmedDescription"]?.flag == true ? body["description"]?.fields : nil)
            return .object([("saved", .bool(true))])
        case .diagnosticsRecover:
            let folder = try await session().recentProject()
            return .object([("paths", .array(try folder.map { try TrackDiscovery.scanFolder($0.path).paths.map(OrderedJSON.string) } ?? []))])
        case .diagnosticsEvent:
            guard text("code") == "PREVIEW.RENDER_FAILED" else { throw StudioAPI.Failure.request("Unknown diagnostics operation.") }
            await reports.forget()
            // The service keeps it when it runs: it also has the events around it.
            if try await peer?.askIfRunning("api/diagnostics/event", body) == nil { try await session().record("PREVIEW.RENDER_FAILED") }
            return .object([("recorded", .bool(true))])
        case .diagnosticsFixture:
            try await runChecks()
            return try await diagnostics()
        case .implementations: return await implementations()
        case .assets:
            let files = (body["files"]?.array ?? []).compactMap(\.text)
            return .object([("items", .array(try files.map { try TrackDiscovery.assets(for: $0).json }))])
        case .expand: return expanded(text("path"), kind: body["kind"]?.text ?? "audio")
        default: throw StudioUnavailable(operation, .notYetNative)
        }
    }

    /// A typed path, resolved as the file dialog would have. What is wrong with it is part of the answer.
    private func expanded(_ typed: String, kind: String) -> OrderedJSON {
        func answer(_ paths: [String], _ error: String? = nil) -> OrderedJSON {
            .object([("paths", .array(paths.map(OrderedJSON.string)))] + (error.map { [("error", OrderedJSON.string($0))] } ?? []))
        }
        var path = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" || path.hasPrefix("~/") { path = Locations.home(environment.variables).path + path.dropFirst() }
        var folder: ObjCBool = false
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &folder) else { return answer([], "No such file or folder: \(path)") }
        switch kind {
        case "audioFolder":
            guard folder.boolValue else { return answer([], "That path is not a folder.") }
            do {
                let found = try TrackDiscovery.scanFolder(path).paths
                return answer(found, found.isEmpty ? "No supported audio files in that folder." : "")
            } catch { return answer([], error.localizedDescription) }
        case "folder": return folder.boolValue ? answer([path]) : answer([], "That path is not a folder.")
        default: return folder.boolValue ? answer([], "That path is not a file.") : answer([path])
        }
    }

    private func session() throws -> SupportSession {
        guard case .success(let session) = support else { throw StudioAPI.Failure.request("The local diagnostics folder is unavailable.") }
        return session
    }

    // MARK: Start-up

    private func defaults() async -> OrderedJSON {
        let system = catalogue["systems"]?[StudioEnvironment.system]
        // The catalogue's hints are for a checkout with Python.
        let install = ["macos": "With Homebrew: brew install ffmpeg-full", "linux": "Install ffmpeg with your package manager. On Ubuntu: sudo apt install ffmpeg"]
        let hint: [(String, OrderedJSON)] = environment.nativeOnly ? install[StudioEnvironment.system].map { [("ffmpegHint", .string("Protoke needs FFmpeg with subtitle support. " + $0))] } ?? [] : []
        let own = (system?.fields ?? []).filter { hint.isEmpty || $0.0 != "ffmpegHint" } + hint
        // Built up in steps: as one expression it is too much for the compiler on Linux.
        var fields: [(String, OrderedJSON)] = catalogue["defaults"]?.fields ?? []
        fields += catalogue["options"]?.fields ?? []
        fields += own
        fields.append(("faceExpressions", await faces.catalogue()))
        fields.append(("engines", .array(await engines())))
        fields.append(("separators", .array(separators())))
        fields.append(("acousticPilotAvailable", .bool(pilot != nil)))
        fields.append(("ffmpeg", .bool(await reports.findFFmpeg() != nil)))
        fields += soundTiming()
        return .object(fields)
    }

    private var pilot: URL? { environment.tool("PROTOKE_E23_CLI") }

    private func described(_ kind: OrderedJSON, _ reason: String, lacksModel: Bool = false) -> OrderedJSON {
        .object([("name", kind["name"] ?? .null), ("label", kind["label"] ?? .null), ("detail", kind["detail"] ?? .null),
                 ("available", .bool(reason.isEmpty)), ("reason", .string(reason)),
                 ("installHint", lacksModel ? .string("") : kind["installHint"] ?? .null)])
    }

    /// `transcribe.probe()`.
    private func engines() async -> [OrderedJSON] {
        let absent = "Its speech model is not installed. Set it up in Settings."
        let mlxReady = components.store.status(ModelCatalogue.speechMLX).state == .ready
        let onnxReady = components.store.status(ModelCatalogue.speechONNX).state == .ready
        var found: [(name: String, row: OrderedJSON, available: Bool)] = []
        for kind in catalogue["engines"]?.items ?? [] {
            let name = kind["name"]?.text ?? ""
            // This one is made of Python packages.
            if environment.nativeOnly, name == "faster-whisper" { continue }
            let reason: String
            switch name {
            case "mlx-parakeet":
                if !StudioEnvironment.isAppleSilicon { reason = "Requires Apple silicon" }
                else if await components.mlxVersion() != nil { reason = mlxReady ? "" : absent }
                else { reason = missing([("parakeet_mlx", "parakeet-mlx")]) }
            case "onnx-parakeet":
                reason = components.onnxLibrary != nil ? (onnxReady ? "" : absent)
                    : missing([("onnx_asr", "onnx-asr"), ("onnxruntime", "onnxruntime"), ("numpy", "numpy")])
            case "macwhisper":
                #if os(macOS)
                reason = environment.which("mw") == nil ? "The mw command-line tool is not installed" : ""
                #else
                reason = "macOS only"
                #endif
            default: reason = missing([("faster_whisper", "faster-whisper")])
            }
            found.append((name, described(kind, reason, lacksModel: reason == absent), reason.isEmpty))
        }
        // The other Parakeet comes first when only its model is here.
        if let mlx = found.firstIndex(where: { $0.name == "mlx-parakeet" }), let onnx = found.firstIndex(where: { $0.name == "onnx-parakeet" }),
           mlx < onnx, !mlxReady, onnxReady, found[onnx].available {
            found.insert(found.remove(at: onnx), at: mlx)
        }
        return found.map(\.row)
    }

    private func separators() -> [OrderedJSON] {
        let own: OrderedJSON = .object([("name", .string("protoke")), ("label", .string("MDX-Net")), ("detail", .string("Runs in Protoke itself")),
                                        ("available", .bool(components.canSeparate)), ("reason", .string(components.canSeparate ? "" : "The separation model is not set up")),
                                        ("installHint", .string("Settings › Recognition components"))])
        return [own] + (environment.nativeOnly ? [] : catalogue["separators"]?.items ?? []).map { kind in
            described(kind, missing((kind["requires"]?.items ?? []).compactMap { pair in
                guard let words = pair.items?.compactMap(\.text), words.count == 2 else { return nil }
                return (words[0], words[1])
            }))
        }
    }

    /// What this build lacks, or the first of the service's packages that is not there.
    private func missing(_ packages: [(module: String, name: String)]) -> String {
        if environment.nativeOnly { return "This build of Protoke does not have it" }
        return packages.first { environment.python?.has($0.module) != true }.map { "\($0.name) is not installed" } ?? ""
    }

    // MARK: Faces

    private func facePreview(_ body: StudioSettings) throws -> OrderedJSON {
        let dials = faces.clean(body["dials"].map(OrderedJSON.init) ?? .null)
        func values(_ group: String) -> [Double] { (dials[group]?.fields ?? []).compactMap(\.1.double) }
        let columns = body["columns"].map { $0.number ?? .nan } ?? 36, motion = body["motion"].map { $0.number ?? .nan } ?? 1
        guard abs(columns) < 1e6, abs(motion) < 1e6, let frames = FacePreview.frames(
            eye: values("eye"), mouth: values("mouth"), sharpness: dials["sharpness"]?.double ?? 0, matrix: body["style"]?.text == "matrix",
            columns: Int(columns), motion: motion) else { throw StudioAPI.Failure.request("Could not draw that face: its settings are out of range.") }
        return .object([
            ("frames", .array(frames.map { frame in
                .object([("shapes", .array(frame.shapes.map { .array($0.map { .array([.integer($0.x), .integer($0.y)]) }) })),
                         ("offset", .array([.double(frame.offset.x), .double(frame.offset.y)])), ("tilt", .double(frame.tilt))])
            })), ("fps", .integer(FacePreview.framesPerSecond)), ("unit", .double(FacePreview.unit)),
        ])
    }

    // MARK: Capabilities

    private func analysis() async -> OrderedJSON {
        let runtime = await components.alignmentRuntime(), version = runtime?["version"]?.text
        let state = version != nil ? "ready" : runtime?["found"]?.truthy == true ? "runtime-incompatible" : "runtime-absent"
        let music = state == "ready" ? await components.modelState(ModelCatalogue.musicLyrics) : state
        let phonemes = state != "ready" ? state : environment.which("espeak-ng") == nil ? "runtime-absent" : await components.modelState(ModelCatalogue.phonemes)
        return .object([("onnxRuntime", version.map(OrderedJSON.string) ?? .null), ("qualifiedRuntime", runtime?["qualified"] ?? .null),
                        ("music", .string(music)), ("phonemes", .string(phonemes)), ("pilot", .string(pilotState()))]
                       + (environment.wordSoundsModel == nil ? [] : [("sounds", .string(phonemes))]))
    }

    /// `acoustic_pilot.capability()`.
    private func pilotState() -> String {
        let models = AcousticQualification.defaultModels(environment: environment.variables)
        guard let pilot, let espeak = environment.which("espeak-ng") else { return "runtime-absent" }
        guard ["e9-e10.json", "ownership.json"].allSatisfy({ TrackDiscovery.isFile(models.appendingPathComponent($0).path) }) else { return "model-absent" }
        if case .qualified = AcousticQualification(helper: pilot, models: models, espeak: espeak).check() { return "ready" }
        return "qualification-mismatch"
    }

    private func rendering() async -> OrderedJSON {
        func probe(_ tool: URL, _ backend: String) async -> OrderedJSON {
            guard let answer = await reports.report(tool, ["--probe-json"], timeout: 12), answer["contract"]?.double == 1,
                  answer["backend"]?.text == backend else {
                return .object([("ready", .bool(false)), ("backend", .string(backend)), ("problem", .string("Native renderer capability probe failed."))])
            }
            return answer
        }
        if let metal = environment.tool("PROTOKE_RENDER_CLI") { return await probe(metal, "metal") }
        if let portable = environment.tool("PROTOKE_PORTABLE_RENDER") { return await probe(portable, "webgpu") }
        return .object([("ready", .bool(false)), ("backend", .string("compatibility")), ("problem", .string("A native compositor is unavailable on this system."))])
    }

    /// The switch for experimental sound timing: absent, ready, or with what it still needs.
    private func soundTiming() -> [(String, OrderedJSON)] {
        guard components.offersSoundTiming else { return [] }
        let needs = components.soundTimingNeeds()
        return [("wordSoundsAvailable", .bool(needs == nil))] + (needs.map { [("wordSoundsNeeds", .string($0))] } ?? [])
    }

    // MARK: Components and caches

    private func componentStatus() async throws -> OrderedJSON {
        var rows: [(String, OrderedJSON)] = []
        // Only the service knows how something that it installs is going.
        let running = try await peer?.askIfRunning("api/studio/component-status", [:]).flatMap { try OrderedJSON.parse($0) }
        for name in await components.offered() {
            let row = await components.status(name)
            if installedByPython(name), row["running"]?.flag != true, let theirs = running?[name.rawValue],
               theirs["running"]?.flag == true || theirs["error"]?.text != nil {
                rows.append((name.rawValue, theirs))
                continue
            }
            rows.append((name.rawValue, row))
        }
        return .object(rows)
    }

    private func change(_ operation: StudioOperation, _ body: StudioSettings) async throws -> OrderedJSON {
        guard let name = component(body) else { throw StudioAPI.Failure.request("Unknown component '\(body["component"]?.text ?? "")'") }
        switch operation {
        case .componentCheck: return await components.start(name, checking: true)
        case .componentStop: return await components.stop(name)
        case .componentRemove:
            guard body["confirmed"]?.flag == true else { throw StudioAPI.Failure.request("Confirm the removal first.") }
            guard try await !isBusy() else { throw StudioAPI.Failure.request("Wait for the current preparation or export before removing models.") }
            return try await components.remove(name)
        default:
            guard body["confirmed"]?.flag == true else { throw StudioAPI.Failure.request("Confirm the component setup first.") }
            return await components.start(name, checking: false)
        }
    }

    /// Whether the service is preparing or exporting, or starting in order to.
    private func isBusy() async throws -> Bool {
        if queues.areRunning { return true }
        if await peer?.state() == .starting { return true }
        return try await peer?.askIfRunning("api/implementations", nil).flatMap { try OrderedJSON.parse($0) }?["busy"]?.flag == true
    }

    private func evidenceCache(clear: Bool) async throws -> OrderedJSON {
        let files = FileManager.default, root = environment.cache.appendingPathComponent("musical")
        if clear {
            guard try await !isBusy() else { throw StudioAPI.Failure.request("Wait for the current preparation or export before clearing evidence.") }
            for name in ["decoded", "features", "events", "curves"] where files.fileExists(atPath: root.appendingPathComponent(name).path) {
                try files.removeItem(at: root.appendingPathComponent(name))
            }
        }
        let folders = ((try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter(\.hasDirectoryPath)
        return .object(folders.map { folder in
            let inside = files.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
            let bytes = (inside?.allObjects as? [URL] ?? []).reduce(0) { sum, url in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                return sum + (values?.isRegularFile == true ? values?.fileSize ?? 0 : 0)
            }
            return (folder.lastPathComponent, .integer(bytes))
        })
    }

    // MARK: Diagnostics

    /// Who did each part of the work in this session, counted as it happened.
    private func implementations() async -> OrderedJSON {
        let answer = try? await peer?.askIfRunning("api/implementations", nil)
        let theirs = answer.flatMap { try? OrderedJSON.parse($0) }
        var parts = theirs?["parts"]?.fields ?? []
        for (part, who, count) in work.all {
            if let known = parts.firstIndex(where: { $0.0 == part }) {
                let others = (parts[known].1.fields ?? []).filter { $0.0 != who }, before = Int(parts[known].1[who]?.double ?? 0)
                parts[known].1 = .object([(who, .integer(count + before))] + others)
            } else { parts.append((part, .object([(who, .integer(count))]))) }
        }
        return .object([("nativeOnly", .bool(environment.nativeOnly)), ("serviceRunning", .bool(theirs != nil)),
                        ("serviceStopped", .bool(await peer?.state() == .stopped)), ("busy", .bool(queues.areRunning || theirs?["busy"]?.flag == true)),
                        ("parts", .object(parts))])
    }

    private func diagnostics() async throws -> OrderedJSON {
        let session = try session()
        let peerReport = try await peer?.askIfRunning("api/diagnostics", nil).flatMap { try OrderedJSON.parse($0)["report"] }
        let version = await ffmpegVersion(), phonemes = await components.modelState(ModelCatalogue.phonemes) == "ready"
        let theirs = peerReport?["dependencies"]?["tools"], encoders = try await hardwareEncoders()
        let models = catalogue["engines"]?.items ?? []
        let tools: [(String, OrderedJSON)] = [("Python", theirs?["Python"] ?? .null), ("FFmpeg", version)]
            + ["numpy", "onnxruntime", "onnxruntime-silicon"].map { ($0, theirs?[$0] ?? .null) }
        let recognition = await engines().map { row in
            OrderedJSON.object([("engine", row["name"] ?? .null), ("available", row["available"] ?? .null),
                                ("model", models.first { $0["name"] == row["name"] }?["model"] ?? .null)])
        }
        let dependencies = OrderedJSON.object([
            ("tools", .object(tools)),
            ("phoneticModel", .object([("available", .bool(phonemes)), ("revision", .string(ModelCatalogue.phonemes.revision))])),
            ("hardwareEncoders", peerReport?["dependencies"]?["hardwareEncoders"] ?? encoders), ("recognition", .array(recognition)),
            ("separation", .array(separators().map { .object([("engine", $0["name"] ?? .null), ("available", $0["available"] ?? .null)]) })),
            ("analysis", await analysis()),
        ])
        return await session.snapshot(.init(application: application(), capabilities: await rendering(), dependencies: dependencies,
                                            implementations: await implementations()["parts"] ?? .object([]), peer: peerReport, fixture: checks.last))
    }

    /// Whether FFmpeg reaches this computer's video encoders (`render_composition.encoder_capabilities`). The Metal renderer has its own.
    private func hardwareEncoders() async throws -> OrderedJSON {
        guard let ffmpeg = await reports.findFFmpeg() else { return .array([]) }
        var rows: [OrderedJSON] = []
        for codec in ["h264", "hevc"] {
            for (encoder, state) in try await HardwareEncoders.shared.tried(codec, ffmpeg: ffmpeg.path, ffprobe: await ffprobe()?.path, width: 128, height: 128, fps: 30) {
                rows.append(.object([("encoder", .string(encoder.name)), ("state", .string(state.rawValue)), ("pixelFormat", .string(encoder.pixelFormat)),
                                     ("width", .integer(128)), ("height", .integer(128)), ("fps", .integer(30))]))
            }
        }
        return .array(rows)
    }

    /// FFmpeg's companion: the one beside it, or else any there is.
    private func ffprobe() async -> URL? {
        let beside = await reports.findFFmpeg()?.deletingLastPathComponent().appendingPathComponent("ffprobe")
        return beside.flatMap { StudioEnvironment.isProgram($0) ? $0 : nil } ?? environment.which("ffprobe")
    }

    /// Runs the built-in checks and keeps their results for the reports of this session.
    private func runChecks() async throws {
        guard checks.begin() else { throw StudioAPI.Failure.request("The built-in checks are already running.") }
        var results: OrderedJSON?
        defer { checks.end(results) }
        let ffmpeg = await reports.findFFmpeg(), ffprobe = await ffprobe()
        let found = try await BuiltInChecks(renderer: (environment.tool("PROTOKE_RENDER_CLI") ?? environment.tool("PROTOKE_PORTABLE_RENDER"))?.path, ffmpeg: ffmpeg?.path, ffprobe: ffprobe?.path).run()
        if found.contains(where: { $0.1 == .failed }) { try await session().record("FIXTURE.FAILED") }
        results = .object(found.map { ($0.0.rawValue, .string($0.1.rawValue)) })
    }

    private func application() -> OrderedJSON {
        let info = resources.flatMap { try? OrderedJSON.parse(Data(contentsOf: $0.appendingPathComponent("build-info.json"))) }
        let version = SupportSession.version(info?["version"]?.text), variant = SupportSession.tag(info?["variant"]), commit = info?["commit"]?.text ?? ""
        return .object([("name", .string("Protoke")), ("version", version == .null ? .string("2.0.1") : version),
                        ("variant", variant == .null ? .string("source") : variant),
                        ("commit", commit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil ? .string(commit) : .null)])
    }

    private func ffmpegVersion() async -> OrderedJSON {
        guard let answer = await reports.answer(await reports.findFFmpeg(), ["-version"], timeout: 4) else { return .null }
        let text = String(decoding: answer, as: UTF8.self)
        guard let range = text.range(of: "^ffmpeg version [0-9]+(\\.[0-9]+){0,3}", options: .regularExpression) else { return .null }
        return .string(String(text[range].dropFirst("ffmpeg version ".count)))
    }
}

/// The queues opened here, by their id.
private final class Queues: @unchecked Sendable {
    private let lock = NSLock()
    private var open: [String: SongQueue] = [:]
    subscript(id: String) -> SongQueue? { lock.withLock { open[id] } }
    func add(_ queue: SongQueue) { lock.withLock { open[queue.id] = queue } }
    func remove(_ id: String) { _ = lock.withLock { open.removeValue(forKey: id) } }
    func removeAll() -> [SongQueue] { lock.withLock { defer { open = [:] }; return Array(open.values) } }
    var areRunning: Bool { lock.withLock { open.values.contains { $0.board.isRunning } } }
}

private final class CheckResults: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false, results: OrderedJSON?
    var last: OrderedJSON? { lock.withLock { results } }
    func begin() -> Bool { lock.withLock { defer { running = true }; return !running } }
    func end(_ found: OrderedJSON?) { lock.withLock { running = false; if let found { results = found } } }
}

private final class WorkLog: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [(part: String, who: String, count: Int)] = []
    func count(_ part: String, by who: String = "native") {
        lock.withLock {
            if let known = counts.firstIndex(where: { $0.part == part && $0.who == who }) { counts[known].count += 1 } else { counts.append((part, who, 1)) }
        }
    }
    var all: [(part: String, who: String, count: Int)] { lock.withLock { counts } }
}
