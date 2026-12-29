import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// What the studio around a queue does for it.
public struct StudioServices: Sendable {
    public var context: @Sendable () async -> StudioContext
    /// What songs can be prepared with. Asked for only when one has to be.
    public var tools: @Sendable () async -> PreparationTools
    /// Keeps a look under a name for other songs.
    public var savePreset: @Sendable (String?, PyValue) async throws -> Void
    /// Adds a code to the support log, with the renderer, encoder and size it is about.
    public var event: @Sendable (String, PyDict) async -> Void
    /// Counts a part of the work as done here, or by `ffmpeg`.
    public var used: @Sendable (String, String) -> Void
    public var savedProject: @Sendable (URL) -> Void
    /// Adds a finished video and the motions it shows to the statistics.
    public var exported: @Sendable (PyValue, [String]) async throws -> Void

    public init(context: @escaping @Sendable () async -> StudioContext, tools: @escaping @Sendable () async -> PreparationTools = { PreparationTools() },
                savePreset: @escaping @Sendable (String?, PyValue) async throws -> Void,
                event: @escaping @Sendable (String, PyDict) async -> Void, used: @escaping @Sendable (String, String) -> Void, savedProject: @escaping @Sendable (URL) -> Void,
                exported: @escaping @Sendable (PyValue, [String]) async throws -> Void) {
        (self.context, self.tools, self.savePreset, self.event, self.used, self.savedProject, self.exported) = (context, tools, savePreset, event, used, savedProject, exported)
    }
    func used(_ part: String) { used(part, "native") }
}

/// The songs someone works on, from opening to export: the native owner of
/// what the Python service calls a job. Its answers have the service's shape.
///
/// The songs belong to the actor, so edits happen one after another. Progress
/// is on a board that can be read, and stopped, while a song is being worked on.
public actor SongQueue {
    typealias Failure = PreparedState.Unsupported

    public nonisolated let id: String
    public nonisolated let board: Board
    let services: StudioServices
    private var items: [SongOpener.Item]
    private let request: PyDict
    var songs: [Int: OpenSong] = [:]
    private let folder: String
    /// The songs of the shared lyric sheet, once it was read.
    private var sheets: [LyricSheet]?

    /// Checks the request as the service does, so a mistake is an answer and not a failed queue.
    public init(_ request: PyValue, _ services: StudioServices) async throws {
        let context = await services.context()
        items = try SongOpener.items(request, defaults: context.defaults)
        _ = try VideoFormat.named(request["format"]?.string ?? context.defaults.text("format"))
        self.request = request.dictValue ?? PyDict()
        self.services = services
        id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        folder = ProjectManifest.realPath(FileManager.default.temporaryDirectory.path) + "/protoke-studio-" + id
        // Lyrics and sound lie here, and other systems share this place between their users.
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        board = Board(id, items.map(\.name), items.map(\.audio))
    }

    /// Whether this queue does everything in the request that the Python service would.
    /// - canRecognise: a bundled speech recogniser runs here and has its model.
    /// - separation: whether a voice can be separated here, and by the service, which also has Demucs.
    public static func isComplete(_ request: PyValue, _ context: StudioContext, canRecognise: Bool, separation: (here: Bool, service: Bool)) -> Bool {
        SongOpener.isComplete(request, context, canRecognise: canRecognise, separation: separation)
    }

    // MARK: Progress

    /// The state of the queue as `api/status` answers it.
    public final class Board: @unchecked Sendable {
        private let lock = NSLock()
        private var fields: PyDict
        private var rows: [PyDict]
        private var files: [Int: [String: String]] = [:]
        private var cancelled = false
        private var task: Task<Void, Never>?

        init(_ id: String, _ names: [String], _ files: [String]) {
            fields = PyDict([("id", .str(id)), ("status", "running"), ("stage", "queued"), ("progress", 0.0), ("current", ""), ("itemIndex", 0), ("preparing", true),
                             ("items", .list(files.map { .dict(PyDict([("audio", .str($0))])) })), ("log", []), ("results", []), ("errors", [])])
            rows = names.map { PyDict([("name", .str($0)), ("state", "queued")]) }
        }

        public var answer: PyValue { lock.withLock { .dict(fields.with(("review", .list(rows.map(PyValue.dict))))) } }
        public var isRunning: Bool { lock.withLock { fields["status"] == "running" } }
        var isCancelled: Bool { lock.withLock { cancelled } }
        /// A file of a song: `audio`, `art`, `vocals` or `preview`.
        public func media(_ index: Int, _ kind: String) -> String? { lock.withLock { files[index]?[kind] } }
        func publish(_ index: Int, _ open: OpenSong) {
            let known = ["audio": open.mix, "art": open.artwork, "vocals": open.song.voicePreview, "preview": open.clip].compactMapValues { $0 }
            lock.withLock { files[index] = known }
        }
        func row(_ index: Int) -> PyDict { lock.withLock { rows[index] } }
        var errors: [PyValue] { lock.withLock { rows.compactMap { $0["error"]?.ifTruthy } } }
        var results: [PyValue] { lock.withLock { fields["results"]?.listValue ?? [] } }

        func set(_ changes: (String, PyValue)...) { lock.withLock { for (key, value) in changes { fields[key] = value } } }
        func append(_ key: String, _ value: String) { lock.withLock { fields[key] = .list((fields[key]?.listValue ?? []) + [.str(value)]) } }
        func update(_ index: Int, _ state: String, _ values: PyDict = PyDict()) {
            lock.withLock { rows[index].update(values.with(("state", .str(state)))) }
        }
        func log(_ message: String) {
            let time = Date().formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: .current))
            append("log", "[\(time)] \(message)")
        }
        func begin(_ changes: (String, PyValue)...) {
            lock.withLock {
                cancelled = false
                for (key, value) in changes + [("status", "running"), ("stage", "queued"), ("progress", 0.0), ("cancelRequested", false)] { fields[key] = value }
            }
        }
        func run(_ task: Task<Void, Never>) { lock.withLock { self.task = task } }

        /// Stops what is running. It may be called at any time.
        public func cancel() {
            lock.withLock {
                guard fields["status"] == "running" else { return }
                cancelled = true
                fields["cancelRequested"] = true
                task?.cancel()
            }
        }
        /// Does the step that cannot be taken back, unless the queue was stopped before it.
        func commit<Result>(_ step: () throws -> Result) throws -> Result {
            try lock.withLock {
                if cancelled { throw Stopped() }
                return try step()
            }
        }
        public func finish() async { await lock.withLock { task }?.value }
    }

    struct Stopped: Error {}
    func check() throws { if board.isCancelled { throw Stopped() } }

    // MARK: Opening

    public nonisolated func prepare() { board.run(Task { await self.open(nil) }) }

    private func open(_ chosen: [Int]?) async {
        let context = await services.context()
        var outputs = Set(songs.values.compactMap(\.song.outputPath).map { ProjectManifest.realPath($0).lowercased() }), stopped = false
        for index in chosen ?? Array(items.indices) {
            let item = items[index]
            do {
                try check()
                board.set(("itemIndex", .int(index)), ("current", .str((item.audio as NSString).lastPathComponent)), ("stage", "queued"), ("progress", 0.0))
                board.update(index, "preparing", PyDict([("error", .none)]))
                let place = folder + "/\(index)"
                try? FileManager.default.removeItem(atPath: place)
                try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
                let opened: OpenSong, work: [String], isMacWhisper: Bool
                do {
                    _ = try SongOpener.prepared(item, request, context)
                    board.set(("stage", "karaoke"), ("progress", 0.5))
                    opened = try SongOpener.open(item, request, context, folder: place)
                    (work, isMacWhisper) = ([], false)
                    board.log("Opened as it was saved, without analysing the song again.")
                } catch let need as SongOpener.NeedsPreparing {
                    if item.project?.document != nil { board.log("Preparing this project again. \(need.reason)") }
                    let ready = try await preparer(item, context, place).run()
                    try check()
                    board.set(("stage", "direction"), ("progress", 0.985))
                    opened = try SongOpener.open(ready, item, context, folder: place)
                    (work, isMacWhisper) = (ready.work, ready.recogniser == Recogniser.macWhisper)
                }
                try check()
                guard let output = opened.song.outputPath, outputs.insert(ProjectManifest.realPath(output).lowercased()).inserted else {
                    throw Failure("Another song has the same output filename. Choose separate output folders.")
                }
                songs[index] = opened
                board.publish(index, opened)
                for part in work { services.used(part, isMacWhisper && part == "Recognition" ? Recogniser.macWhisper : "native") }
                report(opened)
                board.update(index, "ready", opened.song.summary().with(("error", .none)))
                services.used("Project persistence")
            } catch where board.isCancelled || error is Stopped {
                // A step that was stopped may fail in its own way.
                board.update(index, "queued")
                stopped = true
                break
            } catch {
                await services.event("PREPARE.FAILED", PyDict())
                board.log("ERROR (\((item.audio as NSString).lastPathComponent)): \(error.localizedDescription)")
                board.update(index, "failedPrepare", PyDict([("error", .str(error.localizedDescription))]))
            }
        }
        let errors = items.indices.compactMap { board.row($0)["error"]?.ifTruthy }
        let status = stopped ? "prepareCancelled" : songs.isEmpty ? "failed" : "review"
        board.set(("stage", status == "review" ? "ready" : "finished"), ("status", .str(status)), ("progress", 1.0), ("preparing", false), ("errors", .list(errors)))
    }

    private func preparer(_ item: SongOpener.Item, _ context: StudioContext, _ place: String) async -> SongPreparer {
        let board = board
        if sheets == nil {
            sheets = []
            if let path = request["lyricsFile"]?.ifTruthy?.string {
                do { sheets = try LyricSheet.album(path) } catch { board.log("Could not read the shared lyric sheet: \(error.localizedDescription)") }
            }
        }
        return await SongPreparer(item: item, request: request, context: context, tools: services.tools(), folder: place, sheets: sheets!,
                                  log: { board.log($0) }, advance: { board.set(("stage", .str($0)), ("progress", .float($1))) })
    }

    // MARK: Operations

    public func close() {
        songs.removeAll()
        try? FileManager.default.removeItem(atPath: folder)
    }

    public func track(_ index: Int) throws -> PyValue {
        guard let open = songs[index] else { throw Failure("Prepared track is unavailable.") }
        return try open.track(visuals: true)
    }

    /// One edit or question, by the last part of its path (`Handler.studio_post`).
    public func perform(_ action: String, _ body: PyValue) async throws -> PyValue {
        if action == "cancel" { board.cancel(); return job }
        guard !board.isRunning else { throw Failure("This queue is still running.") }
        let context = await services.context()
        // The context was awaited, and another request may have started the queue meanwhile.
        guard !board.isRunning else { throw Failure("This queue is still running.") }
        let index = body["track"]?.integer ?? -1, open = songs[index]
        open?.composer.context = context
        func chosen(_ message: String = "Choose a prepared song.") throws -> OpenSong {
            guard let open else { throw Failure(message) }
            return open
        }
        switch action {
        case "look":
            if let open { Look.apply(body.dictValue ?? PyDict(), to: &open.song.settings, defaults: context.defaults) }
            return .dict(PyDict())
        case "render":
            try chooseDestination(body)
            let plan = try exportPlan(body)
            for (index, _) in plan {
                let song = songs[index]!.song
                if let renderer = body["renderer"]?.string, ["automatic", "native", "compatibility"].contains(renderer) { song.settings["renderer"] = .str(renderer) }
                Look.normalise(&song.settings, defaults: context.defaults)
            }
            if let open { Look.apply(body.dictValue ?? PyDict(), to: &open.song.settings, defaults: context.defaults) }
            board.begin(("rendering", true))
            board.run(Task { await self.export(plan) })
            return job
        case "clip":
            let open = try chosen("Choose a valid preview position.")
            defer { board.publish(index, open) }
            return try await clip(open, body, context)
        case "gpu-preview": return try preview(try chosen("Choose a valid preview position."), body, context)
        case "portable-preview": return try preview(try chosen("Choose a valid preview position."), body, context, portable: true)
        case "director": return try direct(try chosen(), body, context)
        case "artwork": 
            let open = try chosen("Choose an artwork file for the prepared song.")
            defer { board.publish(index, open) }
            return try replaceArtwork(open, body)
        case "presentation":
            guard let open, let mode = body["mode"]?.string, SongOpener.modes.contains(mode) else { throw Failure("Choose a karaoke presentation for this song.") }
            try prefer(open.song, "presentation", mode)
            open.song.settings["karaokePresentation"] = .str(mode)
            return try open.track(word: body["word"]?.integer)
        case "pilot-presentation":
            guard let open, open.song.pilotMode != nil, let mode = body["mode"]?.string, ["word", "syllable", "sound", "adaptive"].contains(mode) else {
                throw Failure("The native acoustic pilot has no prepared display mode for this song.")
            }
            open.song.pilotChoice = mode
            return try open.track(word: body["word"]?.integer)
        case "timing-source":
            guard let open, open.song.drafts["observation"] != nil, open.song.timingSource != nil, let source = body["source"]?.string, ["performance", "observation"].contains(source) else {
                throw Failure("There is no alternate timeline for this song.")
            }
            try prefer(open.song, "source", source)
            open.song.use(timing: source)
            return try reviewed(open, index, nil)
        case "word", "word-focus":
            guard let open, let draft = open.song.draft else { throw Failure("This track has no manual timing queue.") }
            let word = body["word"]?.integer ?? -1
            if action == "word-focus" {
                try draft.check(word, revisit: true)
                return try open.track(word: word)
            }
            let times = body["leaveUntimed"] == .bool(true) ? nil : [body["start"] ?? .none, body["end"] ?? .none]
            try draft.save(word, times, revisit: body["revisit"] == .bool(true))
            services.used("Timing")
            return try reviewed(open, index, body["keepSelection"] == .bool(true) ? word : nil)
        case "project-save": return try save(try chosen(), body, context)
        case "retry-prepare":
            let again = items.indices.filter { ["queued", "failedPrepare"].contains(board.row($0)["state"]?.string) && (body["track"]?.integer ?? $0) == $0 }
            guard !again.isEmpty else { throw Failure("There are no songs to prepare again.") }
            if let cover = body["cover"], cover.truthy {
                guard again.count == 1, let file = cover.string, TrackDiscovery.isFile(file) else { throw Failure("Choose replacement artwork for one song.") }
                items[again[0]].settings["cover"] = cover
            }
            board.begin(("preparing", true))
            board.run(Task { await self.open(again) })
            return job
        case "discard":
            board.set(("status", "discarded"), ("stage", "finished"))
            close()
            return .dict(PyDict([("discarded", true)]))
        case _ where action.hasPrefix("automation"): return try await automate(action, try chosen(), body)
        default: throw Failure("Unknown studio action.")
        }
    }

    private var job: PyValue { .dict(PyDict([("jobId", .str(id))])) }

    /// The track after its timing changed, with its row in the queue brought up to date.
    private func reviewed(_ open: OpenSong, _ index: Int, _ word: Int?) throws -> PyValue {
        let answer = try open.track(word: word)
        board.update(index, board.row(index).text("state"), open.song.summary())
        return answer
    }

    private func prefer(_ song: PreparedState, _ key: String, _ value: String) throws {
        let path = PythonPath.replacingSuffix(song.audio, with: ".karaoke.json"), sum = song.identity() ?? "", saved = readTable(path)
        var kept = saved["audioSHA256"]?.string == sum ? saved : PyDict()
        kept[key] = .str(value)
        kept["audioSHA256"] = .str(sum)
        try writeAtomically(PyValue.dict(kept).dumped(), toPath: path)
    }

    // MARK: Look

    /// The published words, with a time someone is still trying out.
    func words(_ open: OpenSong, _ body: PyValue) throws -> Timeline {
        guard let draft = open.song.draft, let word = body["word"], !word.isNone else { return try open.song.published() }
        return try draft.resolved((word.integer ?? -1, body["start"] ?? .none, body["end"] ?? .none), revisit: body["revisit"] == .bool(true))
    }

    /// - portable: for a client that shows the portable renderer's frames. It gets the recipe as a file, and what to open it with.
    private func preview(_ open: OpenSong, _ body: PyValue, _ context: StudioContext, portable: Bool = false) throws -> PyValue {
        guard let position = body["position"], position.isNumber, let at = position.number, at >= 0, at <= open.song.duration else { throw Failure("Choose a valid preview position.") }
        let timeline = try words(open, body)
        Look.apply(body.dictValue ?? PyDict(), to: &open.song.settings, defaults: context.defaults)
        func fallback(_ reason: String) -> PyValue { .dict(PyDict([("fallback", .str(reason))])) }
        if body["renderer"]?.string == "compatibility" { return fallback("Compatibility preview selected.") }
        if let problem = open.composer.problem { return fallback(problem) }
        let renderer = context.renderer
        if portable, renderer?.isMetal ?? true { return fallback("The portable preview renderer is unavailable. Use Render Preview for a proof.") }
        let place = open.folder + "/gpu-preview-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        do {
            let made = try open.composer.compose(into: place, timeline: timeline)
            let scene = place + "/composition.json"
            if portable { try PyValue.dict(made.recipe).dumped().write(to: URL(fileURLWithPath: scene)) }
            if let old = open.preview { try? FileManager.default.removeItem(atPath: old) }
            open.preview = place
            services.used("Composition")
            report(open)
            if portable, let renderer {
                return .dict(PyDict([("recipe", .str(scene)), ("executable", .str(renderer.tool)), ("duration", made.recipe["duration"]!), ("width", made.recipe["width"]!), ("height", made.recipe["height"]!),
                                     ("intensity", made.recipe["automationIntensity"] ?? 1), ("software", .bool(renderer.isSoftware))]))
            }
            return .dict(PyDict([("composition", .dict(made.recipe)), ("audio", .str(open.song.audio)), ("position", position)]))
        } catch {
            try? FileManager.default.removeItem(atPath: place)
            throw error
        }
    }

    private static let profiles: [String: (String, String, String)] = [
        "precision": ("low", "low", "simple"), "gentle": ("low", "moderate", "lovely"), "cinematic": ("moderate", "high", "elegant"),
        "electronic": ("high", "high", "wild"), "party": ("maximum", "high", "wild"),
    ]

    /// Changes the scene plan. The song keeps its look when that fails.
    private func direct(_ open: OpenSong, _ body: PyValue, _ context: StudioContext) throws -> PyValue {
        let before = open.song.settings
        var changed = before
        for key in Look.director + Look.performance.map(\.key) + SongOpener.appearanceKeys { if let value = body[key] { changed[key] = value } }
        if let name = body["applyProfile"]?.string, let axes = Self.profiles[name] {
            let still = name == "precision"
            for (key, value) in [("directorGeneration", changed.text("compositionMode") != "legacy" ? "e58" : "e26"), ("directorProfile", name), ("directorIntensity", axes.0),
                                 ("directorCreativity", axes.1), ("directorAesthetic", axes.2), ("directorPitch", still ? "off" : "subtle"), ("directorArtwork", still ? "static" : "depth")] {
                changed[key] = .str(value)
            }
            changed["director"] = true
        }
        if body["regenerate"] == .bool(true) {
            changed["director"] = true
            changed["directorSeed"] = .int(Int.random(in: 1..<(1 << 31)))
            if changed.text("compositionMode") != "legacy", ["e54", "e27"].contains(changed.text("directorGeneration")) { changed["directorGeneration"] = "e58" }
        }
        // Choosing a performance is asking for one.
        var (was, wanted) = (before, changed)
        Look.normalise(&was, defaults: context.defaults); Look.normalise(&wanted, defaults: context.defaults)
        if changed["directorGeneration"] == "e54", changed.flag("director"), changed.text("compositionMode") != "legacy", Look.performance.contains(where: { was[$0.key] != wanted[$0.key] }) {
            changed["directorGeneration"] = "e58"
        }
        // Whoever asks for other scenes gets them from today's director. Until then a song keeps those it was saved with.
        if changed["directorGeneration"] == "e27", changed.flag("director"), changed.text("compositionMode") != "legacy",
           Look.director.contains(where: { changed[$0] != before[$0] }) { changed["directorGeneration"] = "e58" }
        Look.normalise(&changed, defaults: context.defaults)
        open.song.settings = changed
        do { return try planned(open) } catch { open.song.settings = before; throw error }
    }

    private func replaceArtwork(_ open: OpenSong, _ body: PyValue) throws -> PyValue {
        let cover = body["cover"] ?? .none
        guard cover.isNone || cover.string.map(TrackDiscovery.isFile) == true else { throw Failure("Choose an artwork file for the prepared song.") }
        let song = open.song, before = (song.cover, song.hasNeutralCover)
        do {
            song.hasNeutralCover = cover.isNone
            song.cover = try cover.string ?? SongOpener.neutralArtwork(open.folder)
            try open.fitArtwork()
            let answer = try planned(open)
            report(open)
            return answer
        } catch {
            (song.cover, song.hasNeutralCover) = before
            try? open.fitArtwork()
            throw error
        }
    }

    /// The scenes of the look in use, planned now if they have to be.
    private func planned(_ open: OpenSong) throws -> PyValue {
        let direction = try open.composer.direct(open.song.published()), plan = direction?.plan
        if open.song.settings["director"] == .bool(true) { services.used("Director planning") }
        report(open)
        return .dict(PyDict([
            ("settings", settings(open, SongOpener.automationKeys + SongOpener.appearanceKeys)),
            ("plan", plan.flatMap { $0.flag("still") ? nil : PyValue.str(Self.summary($0)) } ?? PyValue.none),
            ("scenes", .list((plan?["scenes"]?.listValue ?? []).map { scene in
                .dict(PyDict(["start", "end", "label", "role", "motif", "camera"].map { ($0, scene[$0] ?? .none) }))
            })),
        ]))
    }

    /// Tells what a look needed measured since the song was prepared.
    private func report(_ open: OpenSong) {
        for note in open.composer.notes { board.log(note) }
        for part in open.composer.work { services.used(part) }
        (open.composer.notes, open.composer.work) = ([], [])
    }

    private func settings(_ open: OpenSong, _ keys: [String]) -> PyValue { .dict(PyDict(keys.map { ($0, open.song.settings[$0] ?? .none) })) }

    /// `director.summary`.
    private static func summary(_ plan: PyDict) -> String {
        var roles: [String: Int] = [:]
        let scenes = plan["scenes"]?.listValue ?? [], controls = plan["controls"]
        for scene in scenes { roles[scene["role"]?.string ?? "", default: 0] += 1 }
        let parts = roles.keys.sorted(by: OrderedJSON.precedes).map { "\(roles[$0]!) \($0)" }.joined(separator: ", ")
        let themes = plan["themes"]?.listValue ?? []
        return "\(scenes.count) scenes (\(parts)); \(controls?["aesthetic"]?.string ?? ""), intensity \(controls?["intensity"]?.string ?? ""), "
            + "creativity \(controls?["creativity"]?.string ?? ""), seed \(plan["seed"]?.integer ?? 0)"
            + (themes.isEmpty ? "" : "; lyric themes: \(themes.compactMap { $0["theme"]?.string }.joined(separator: ", ")) (keyword match)")
    }

    // MARK: Musical automation

    private func automate(_ action: String, _ open: OpenSong, _ body: PyValue) async throws -> PyValue {
        let evidence = open.composer.musicalEvidence(), song = open.song
        switch action {
        case "automation-state": return settings(open, SongOpener.automationKeys)
        case "automation-defaults": return .dict(PyDict([("routes", .list(Automation.routes(song.settings.text("automationPreset"))))]))
        case "automation-switch":
            guard let name = body["preset"]?.string, Automation.presets.contains(name) else { throw Failure("Choose a prepared song and a musical preset.") }
            guard name == "off" || evidence != nil else { throw Failure("Prepare musical evidence for this song in Look first.") }
            song.settings["automationPreset"] = .str(name)
            song.settings["automationRoutes"] = PyValue.none
            return .dict(PyDict([("settings", settings(open, SongOpener.automationKeys))]))
        case "automation-curve":
            guard let evidence else { throw Failure("Prepare musical evidence for this song first.") }
            guard let row = Automation.sanitise(body["route"] ?? .none) else { throw Failure("Choose a valid source and destination.") }
            guard let answer = Automation.inspect(evidence, row, song) else { throw Failure("That source or feature is unavailable for this song.") }
            return answer
        case "automation", "automation-save", "automation-preset":
            var changed = song.settings
            for key in ["automationIntensity", "automationRoutes"] { if let value = body[key] { changed[key] = value } }
            Look.normalise(&changed, defaults: await services.context().defaults)
            var patch = PyValue.none
            if action == "automation" || body["automationRoutes"] != nil {
                guard let evidence, let step = song.section("music", "evidence")?["stepUs"] else { throw Failure("Prepare a musical preset before editing routes.") }
                let compiled = Automation.compile(evidence, step, changed)
                patch = .dict(PyDict([("signals", .list(compiled.signals)), ("unavailable", .list(compiled.unavailable)),
                                      ("routes", .dict(PyDict(compiled.routes.keys.sorted().map { layer in
                                          let routes = compiled.routes[layer]!.stablySorted { $0.number("priority", 0) < $1.number("priority", 0) }.map(PyValue.dict)
                                          return (layer, .list(layer == "text" && FixedFocus.isOn(changed) ? FixedFocus.hold(routes) : routes))
                                      })))]))
            }
            if action == "automation-preset" { try await services.savePreset(body["name"]?.string, .dict(changed)) }
            song.settings = changed
            if action == "automation-save" {
                let look = PyDict([("version", 1), ("masterSHA256", .str(song.identity() ?? "")), ("settings", settings(open, SongOpener.automationKeys))])
                try writeAtomically(PyValue.dict(look).dumped(), toPath: PythonPath.replacingSuffix(song.audio, with: ".visual.json"))
            }
            return .dict(PyDict([("settings", settings(open, SongOpener.automationKeys)), ("patch", patch)]))
        default: throw Failure("Unknown studio action.")
        }
    }

    // MARK: Saving

    private func save(_ open: OpenSong, _ body: PyValue, _ context: StudioContext) throws -> PyValue {
        guard let destination = body["destination"]?.string, !destination.isEmpty else { throw Failure("Choose a new project folder.") }
        Look.apply(body.dictValue ?? PyDict(), to: &open.song.settings, defaults: context.defaults)
        let manifest = try open.save(to: destination, packed: body["referenceMedia"] != .bool(true), includeEvidence: body["includeEvidence"] == .bool(true), context: context)
        services.savedProject(manifest)
        services.used("Project persistence")
        return .dict(PyDict([("manifest", .str(manifest.path))]))
    }
}

extension Automation {
    /// `visual_automation.inspect_curve`: a route before and after its response, at up to 160 places.
    static func inspect(_ evidence: Evidence, _ row: PyDict, _ song: PreparedState) -> PyValue? {
        let field = row.text("feature"), isEvent = field.hasPrefix("event:")
        guard let source = evidence.source(row.text("source")), source.features[field] != nil || isEvent else { return nil }
        let values = curve(evidence, source, row), count = min(160, values.count)
        let places: [Int] = (0..<count).map { (i: Int) -> Int in
            if count == 1 { return 0 }
            return i == count - 1 ? values.count - 1 : Int(Double(i) * (Double(values.count - 1) / Double(count - 1)))
        }
        let raw = source.features[field] == nil ? [] : evidence.signal(source, field, places.map { Double($0) * evidence.step })
        let events = source.events.filter { !isEvent || $0["kind"]?.string == String(field.dropFirst(6)) }.prefix(240)
        let duration: PyValue = song.section("music", "evidence")?["durationUs"] ?? .none
        let before: [PyValue] = raw.map(PyValue.float), after: [PyValue] = places.map { PyValue.float(Double(values[$0])) }
        return .dict(PyDict([("source", .str(source.id)), ("duration", duration), ("raw", .list(before)),
                             ("processed", .list(after)), ("events", .list(Array(events)))]))
    }
}
