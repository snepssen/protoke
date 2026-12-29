import CGtk
import Foundation
import ProtokeBackend
import ProtokeCore
import ProtokeProject

enum Stage: String, CaseIterable {
    case media = "Media"
    case sync = "Sync"
    case studio = "Studio"
    case export = "Export"
}

/// The studio's state and actions. `Workspace.swift` shows it; the shared backend does the work.
final class LinuxStudio {
    let window: Widget
    let tabs = horizontal(0)
    let activity = gtk_menu_button_new()!
    let activityDetails = vertical(8)
    let activitySpinner = spinner()
    let primary = horizontal(0)
    let notice = horizontal()
    let noticeText = textLabel("", wrap: true)
    let lower = horizontal(0)
    let inspector = horizontal(0)
    var stageView: PreviewStage!
    var timeline: SyncTimeline?

    private var session: StudioSession?
    var api: StudioClient? { session?.client }
    private var imports = SongImport()

    var stage: Stage = .media
    var inspectorTab = UserDefaults.standard.string(forKey: "studioInspectorTab") ?? "look" {
        didSet { UserDefaults.standard.set(inspectorTab, forKey: "studioInspectorTab") }
    }
    /// Which folded groups are open, by title.
    var opened: Set<String> = []
    var focused = false
    /// Files of a drop that is still arriving.
    var dropped: [String] = []

    var defaults: StudioSettings = [:]
    var gpuCapabilities: StudioSettings = [:]
    var facePresets: [FacePreset] = []
    var savedLooks: [Statistics.Preset] = []
    var settings: StudioSettings = [:]
    /// Songs open with the look they were saved with, unless a saved look was chosen for them.
    var restoresSavedLook = true
    /// The open song still carries a retired musical preset.
    var olderAutomation = false
    var songs: [Song] = []
    var previewSongID: String?
    var previewSong: Song? { songs.first { $0.id == previewSongID } ?? songs.first }

    var job: Job?
    var jobID: String?
    var track: Track?
    var trackIndex = 0
    var choices: [Int: String] = [:]
    var retryExports = false
    var awaitingStatus = false
    var busy = false
    var cancelling = false

    var playback: SyncPlayback?
    var playbackRate = 1.0
    /// How finely the live preview is drawn: 0 follows the computer, 1 is the window's own pixels.
    var previewScale = UserDefaults.standard.double(forKey: "previewScale") { didSet { UserDefaults.standard.set(previewScale, forKey: "previewScale") } }
    var playbackEnd = Double.infinity
    var vocals = false
    var cursor = 0.0
    var timelineCentre = 0.0
    var timelineSpan = max(1, UserDefaults.standard.object(forKey: "timelineSpan") as? Double ?? 6) {
        didSet { UserDefaults.standard.set(timelineSpan, forKey: "timelineSpan") }
    }
    var timing: TimingDraft?
    private var savedTiming: TimingDraft?

    var liveRenderer: PreviewRenderer?
    var liveFrame: PreviewFrame?
    var liveAspect = 16.0 / 9
    var liveWidth = 1920
    var liveIntensity = 1.0
    var liveSoftware = false
    var liveRevision = 0
    var liveSequence = 0
    var livePending = false
    var previewBusy = false
    var previewQueued = false
    /// A problem while an older picture is still shown.
    var previewIssue: String?
    /// Why there is no live picture.
    var previewFallback: String?
    var lookRevision = 0
    var wantsPreview = false
    var directionRevision = 0
    var directing = false
    var directorSummary: String?
    /// The look and direction the preview was built from.
    var appliedLook: StudioSettings = [:]
    var appliedDirection: StudioSettings = [:]

    var duration: Double { track?.summary.duration ?? 0 }
    var timelineWindow: ClosedRange<Double> {
        let length = max(0.001, duration)
        let span = min(timelineSpan, length)
        let first = min(max(0, timelineCentre - span / 2), length - span)
        return first...(first + span)
    }
    var ffmpeg: Bool { defaults["ffmpeg"]?.flag == true }
    var pending: Int { job?.review.reduce(0) { $0 + ($1?.remaining ?? 0) } ?? 0 }
    var running: Bool { awaitingStatus || job?.running == true }
    var locked: Bool { busy || running }
    var editable: Bool { jobID == nil }
    var canPrepare: Bool { ffmpeg && !songs.isEmpty && editable && !busy && songs.allSatisfy { fileIssue($0) == nil } }

    var exportIndices: [Int] {
        guard let job else { return [] }
        func songs(_ states: [String]) -> [Int] { job.review.indices.filter { job.review[$0]?.state.map(states.contains) ?? false } }
        if retryExports { return songs(["failedRender"]) }
        // Once every song has its video, they may all get another one.
        let waiting = songs(["ready"])
        return waiting.isEmpty && !job.running ? songs(["exported", "skipped"]) : waiting
    }
    /// Whether the next export makes videos again that are there already.
    var exportsAgain: Bool { !retryExports && !exportIndices.isEmpty && exportIndices.allSatisfy { ["exported", "skipped"].contains(job?.review[$0]?.state) } }
    /// Where a song's video goes: the folder on screen, or beside the song.
    func outputPath(_ index: Int) -> String? {
        guard let known = job?.review[index]?.output else { return nil }
        let folder = settings["outputDir"]?.text ?? (songs.indices.contains(index) ? URL(fileURLWithPath: songs[index].audio).deletingLastPathComponent().path : nil)
        return folder.map { URL(fileURLWithPath: $0).appendingPathComponent(URL(fileURLWithPath: known).lastPathComponent).path } ?? known
    }
    var exportCount: Int { exportIndices.filter { choices[$0] != "skip" }.count }
    var hasConflicts: Bool { exportIndices.contains { needsChoice($0) && choices[$0] == nil } }

    static let audio = ["wav", "mp3", "m4a", "flac", "aiff", "aif", "ogg"]
    static let images = ["png", "jpg", "jpeg", "webp", "tif", "tiff"]
    static let lyrics = ["md", "txt", "rtf"]
    /// Lists and limits that `api/defaults` describes, which are not settings.
    private static let catalogue: Set<String> = [
        "formats", "motionDefaults", "motionOptions", "engines", "separators", "facePlacements", "faceStyles", "faceExpressions",
        "faceDials", "facePlacementRatios", "visorProfiles", "directorProfiles", "fonts", "ffmpeg", "ffmpegHint",
        "automationPresets", "acousticPilotAvailable",
    ]

    init(application: UnsafeMutablePointer<GtkApplication>, paths: [String]) {
        window = gtk_application_window_new(application)
        stageView = PreviewStage(studio: self)
        buildWindow()
        refresh()
        connect(paths)
    }

    private func connect(_ paths: [String]) {
        run({
            // A release keeps its description beside the program.
            let folder = Bundle.main.executableURL?.deletingLastPathComponent()
            let session = await StudioSession.open(executables: folder, resources: folder)
            let defaults: StudioSettings = try await session.client.request("api/defaults")
            let graphics: StudioSettings? = try? await session.client.request("api/render-capabilities")
            let faces: FaceCatalogue? = try? await session.client.request("api/face/presets", [:])
            let stats: Statistics? = try? await session.client.request("api/stats")
            return (session, defaults, graphics ?? [:], faces?.presets ?? [], stats?.presets ?? [])
        }) { [weak self] result in
            guard let self else { return }
            (session, defaults, gpuCapabilities, facePresets, savedLooks) = result
            session?.opened()
            settings = defaults.filter { !Self.catalogue.contains($0.key) }
            if let renderer = UserDefaults.standard.string(forKey: "renderBackend") { settings["renderer"] = .string(renderer) }
            settings["motionControls"] = defaults["motionDefaults"]
            if var quiet = settings["motionControls"]?.fields {
                quiet["lights"] = .bool(false)
                settings["motionControls"] = .object(quiet)
            }
            settings["reuseJson"] = .bool(true)
            if !paths.isEmpty { addSongs(paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) }
        }
    }

    /// The window is gone: ends what still runs.
    func close() {
        playback = nil
        closeLivePreview()
        session?.close()
    }

    /// Runs one action at a time and shows what became of it.
    func run<Value>(_ operation: @escaping () async throws -> Value, next: @escaping (Value) -> Void) {
        guard !busy else { return }
        busy = true
        showError(nil)
        updateHeader()
        for pane in [lower, inspector] { sensitive(pane, false) }
        quietly(operation) { [weak self] result in
            guard let self else { return }
            busy = false
            switch result {
            case .success(let value): next(value)
            case .failure(let error):
                cancelling = false
                showError(error.localizedDescription)
            }
            refresh()
        }
    }

    /// Runs beside whatever else is going on.
    func quietly<Value>(_ operation: @escaping () async throws -> Value, next: @escaping (Result<Value, Error>) -> Void) {
        Task.detached {
            let result: Result<Value, Error>
            do { result = .success(try await operation()) } catch { result = .failure(error) }
            onGTK { next(result) }
        }
    }

    // MARK: Songs

    /// Asks what files are before they become songs.
    func importFiles(_ paths: [String] = []) {
        guard api != nil, editable, !busy else { return }
        ImportPanel(studio: self, paths: paths).present()
    }

    func openProject() {
        guard editable, !busy else { return }
        pick(window, title: "Choose a saved project", folders: true) { [weak self] in self?.addSongs($0) }
    }

    /// Artwork or lyrics for the song on screen, chosen by hand.
    func chooseAsset(_ asset: Song.Asset) {
        guard editable, !busy else { return }
        guard let song = previewSong else { return showError("Add a song first.") }
        pick(window, title: asset == .cover ? "Choose artwork" : "Choose lyrics", extensions: asset == .cover ? Self.images : Self.lyrics) { [weak self] in
            guard let path = $0.first else { return }
            self?.change(song) { $0.choose(asset, path) }
            self?.refresh()
        }
    }

    func addFound(_ found: [Song]) {
        var seen = Set(songs.map(\.id))
        let new = found.filter { seen.insert($0.id).inserted }
        songs += new
        if let first = new.first { previewSongID = first.id }
        stage = .media
        refresh()
    }

    /// What was dropped on the window. Artwork and lyrics alone go to the song on screen.
    func drop(_ paths: [String]) {
        func kind(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }
        if editable, let song = previewSong, paths.allSatisfy({ (Self.images + Self.lyrics).contains(kind($0)) }) {
            for path in paths { change(song) { $0.choose(Self.images.contains(kind(path)) ? .cover : .lyrics, path) } }
            return refresh()
        }
        addSongs(paths)
    }

    /// Audio files, folders of them, and saved projects.
    func addSongs(_ paths: [String]) {
        guard api != nil, !paths.isEmpty else { return }
        guard editable else { return showError("Start a new queue in Export before adding songs.") }
        let known = imports
        run({
            var imports = known
            return (try imports.open(paths), imports)
        }) { [weak self] (found: SongImport.Found, imports: SongImport) in
            guard let self else { return }
            self.imports = imports
            switch found {
            case .unclear(let paths, let opened):
                addFound(opened)
                onGTK { self.importFiles(paths) }
            case .missing(let manifest, let missing): RelinkPanel(studio: self, manifest: manifest, missing: missing).present()
            case .songs(let found):
                var seen = Set(songs.map(\.id))
                songs += found.filter { seen.insert($0.id).inserted }
                stage = .media
            }
        }
    }

    func change(_ song: Song, _ edit: (inout Song) -> Void) {
        if let index = songs.firstIndex(where: { $0.id == song.id }) { edit(&songs[index]) }
    }

    func fileIssue(_ song: Song) -> String? {
        let files = FileManager.default
        if !files.isReadableFile(atPath: song.audio) { return "Audio file unavailable" }
        if let art = song.cover ?? settings["cover"]?.text, !files.isReadableFile(atPath: art) { return "Artwork unavailable" }
        if let lyrics = song.lyrics, !files.isReadableFile(atPath: lyrics) { return "Lyric sheet unavailable" }
        return nil
    }

    // MARK: Workspaces

    func changeStage(_ stage: Stage) {
        guard self.stage != stage, !busy else { return }
        if self.stage == .sync {
            guard timeline?.readEntries() != false else { return updateHeader() }
            if commitTiming(then: stage) { return }
        }
        self.stage = stage
        refresh()
    }

    func applyLook(_ values: StudioSettings) {
        guard !locked else { return }
        settings.merge(WorkspaceRules.withoutAutomation(values)) { _, selected in selected }
        if values["automationPreset"] != nil { restoresSavedLook = false }
        settings["extremeMode"] = .bool(false)
        if !songs.isEmpty { stage = .studio }
        if track != nil {
            if liveDirection != appliedDirection { redirect(regenerate: false) } else { schedulePreview() }
        }
        refresh()
    }

    // MARK: The queue's job

    func prepare(recognise: Bool = true) {
        guard let api, canPrepare else { return }
        var command = settings
        command["tracks"] = .array(songs.map(\.input))
        command["interruptible"] = .bool(true)
        command["visualOverride"] = .bool(!restoresSavedLook)
        command["recognise"] = .bool(recognise)
        begin("prepare", command: command, api: api)
    }

    private func begin(_ action: String, command: StudioSettings, api: StudioClient) {
        playback?.pause()
        run({ try await api.request("api/studio/\(action)", command, as: JobID.self) }) { [weak self] result in
            self?.jobID = result.jobId
            self?.awaitingStatus = true
            self?.poll(result.jobId)
        }
    }

    func poll(_ id: String) {
        guard let api else { return }
        Task.detached { [weak self] in
            while true {
                do {
                    let status: Job = try await api.request("api/status/\(id)")
                    onGTK { [weak self] in self?.received(status, id) }
                    guard status.running else { break }
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    onGTK { [weak self] in
                        guard let self, jobID == id else { return }
                        awaitingStatus = false
                        showError(error.localizedDescription)
                        refresh()
                    }
                    break
                }
            }
        }
    }

    private func received(_ status: Job, _ id: String) {
        guard jobID == id else { return }
        let started = job?.running != true
        job = status
        awaitingStatus = false
        guard !status.running else { return started ? refresh() : updateHeader() }
        cancelling = false
        // Uncertain words go to Sync first; otherwise the song is ready for the creative stage.
        if status.status == "review", let next = nextPending(after: -1) ?? status.review.firstIndex(where: { $0?.state == "ready" }) {
            openTrack(next, reveal: pending > 0 ? .sync : .studio)
        } else {
            stage = status.rendering == true || status.preparing != true ? .export : .media
        }
        refresh()
    }

    func nextPending(after index: Int) -> Int? {
        let pending = job?.review.indices.filter { (job?.review[$0]?.remaining ?? 0) > 0 } ?? []
        return pending.first { $0 > index } ?? pending.first
    }

    func cancel() {
        guard let api, let jobID, !cancelling else { return }
        cancelling = true
        updateHeader()
        quietly({ try await api.request("api/studio/cancel", ["jobId": .string(jobID)], as: JobID.self) }) { [weak self] result in
            if case .failure(let error) = result {
                self?.cancelling = false
                self?.showError(error.localizedDescription)
            }
        }
    }

    func retryPreparation(_ index: Int? = nil, cover: String? = nil) {
        guard let api, let jobID else { return }
        var command: StudioSettings = ["jobId": .string(jobID)]
        if let index { command["track"] = .number(Double(index)) }
        if let cover {
            command["cover"] = .string(cover)
            if let index, songs.indices.contains(index) { songs[index].choose(.cover, cover) }
        }
        for key in ["engine", "mwCmd", "reuseJson"] { command[key] = settings[key] }
        begin("retry-prepare", command: command, api: api)
    }

    func reset(keepSongs: Bool) {
        guard let api, let jobID, !running else { return }
        // A queue that is gone already must not hold the window.
        run({ try? await api.request("api/studio/discard", ["jobId": .string(jobID)], as: StudioSettings.self) }) { [weak self] _ in
            guard let self else { return }
            leaveTrack()
            job = nil
            self.jobID = nil
            choices = [:]
            retryExports = false
            if !keepSongs {
                songs = []
                restoresSavedLook = true
            }
            stage = .media
        }
    }

    private func leaveTrack() {
        playback = nil
        closeLivePreview()
        track = nil
        timing = nil
        savedTiming = nil
        previewIssue = nil
        previewFallback = nil
        directorSummary = nil
    }

    // MARK: The open song

    func trackCommand() -> StudioSettings? {
        jobID.map { ["jobId": .string($0), "track": .number(Double(trackIndex))] }
    }

    /// Opens a prepared song with its own look. The song left behind keeps its edits.
    func openTrack(_ index: Int, reveal: Stage = .sync) { afterDirection { [weak self] in self?.loadTrack(index, reveal: reveal) } }

    private func loadTrack(_ index: Int, reveal: Stage) {
        guard let api, let jobID, !busy, timeline?.readEntries() != false else { return }
        let edit = editedWordCommand(), look = track == nil ? nil : trackCommand()?.merging(liveCommand()) { _, value in value }
        playback?.pause()
        run({
            if let edit { let _: Track = try await api.request("api/studio/word", edit) }
            if let look { let _: StudioSettings = try await api.request("api/studio/look", look) }
            let track: Track = try await api.request("api/studio/\(jobID)/\(index)/track")
            let status: Job = try await api.request("api/status/\(jobID)")
            return (track, status)
        }) { [weak self] track, status in
            guard let self else { return }
            leaveTrack()
            job = status
            trackIndex = index
            liveIntensity = track.settings["automationIntensity"]?.number ?? 1
            olderAutomation = WorkspaceRules.hasOlderAutomation(track.settings)
            for key in WorkspaceRules.songKeys { settings[key] = track.settings[key] }
            (appliedLook, appliedDirection) = (liveLook, liveDirection)
            vocals = track.vocalPreview && vocals
            (cursor, timelineCentre) = (0, 0)
            updateTrack(track)
            stage = reveal
            replaceAudio()
            refreshPreview()
        }
    }

    func updateTrack(_ updated: Track, preservingWaveform: Bool = false, centreSelection: Bool = true) {
        var updated = updated
        if preservingWaveform { updated.visuals = track?.visuals }
        track = updated
        timing = updated.focus.map(TimingDraft.init)
        savedTiming = timing
        if centreSelection, let timing {
            playback?.pause()
            cursor = timing.start
            playback?.seek(to: cursor)
            timelineCentre = timing.end - timing.start <= timelineSpan ? (timing.start + timing.end) / 2 : timing.start
        }
    }

    /// One request that answers with the changed song. Words edited before it are saved first.
    func change(_ route: String, _ values: StudioSettings, centre: Bool = false, next: (() -> Void)? = nil) {
        guard let api, let jobID, var command = trackCommand(), timeline?.readEntries() != false else { return }
        let edit = route == "word" ? nil : editedWordCommand()
        command.merge(values) { _, value in value }
        let request = command
        run({
            if let edit { let _: Track = try await api.request("api/studio/word", edit) }
            let changed: Track = try await api.request("api/studio/\(route)", request)
            let status: Job = try await api.request("api/status/\(jobID)")
            return (changed, status)
        }) { [weak self] changed, status in
            self?.updateTrack(changed, preservingWaveform: true, centreSelection: centre)
            self?.job = status
            next?()
            self?.refreshPreview()
        }
    }

    @discardableResult
    func commitTiming(then stage: Stage = .sync) -> Bool {
        guard let command = editedWordCommand(), !busy else { return false }
        change("word", command) { [weak self] in self?.stage = stage }
        return true
    }

    func selectWord(_ index: Int) {
        guard let track, track.canEditWords == true, track.words.indices.contains(index), index != track.focus?.index else { return }
        change("word-focus", ["word": .number(Double(index))], centre: true)
    }

    func saveWord(untimed: Bool) {
        guard untimed || timeline?.readEntries() != false, let command = wordCommand(untimed: untimed) else { return }
        change("word", command, centre: true)
    }

    func setPresentation(_ mode: String) {
        change(track?.acousticPilot?.status == "ready" ? "pilot-presentation" : "presentation",
               ["mode": .string(mode), "word": track?.focus.map { .number(Double($0.index)) } ?? .null])
    }

    private func editedWordCommand() -> StudioSettings? {
        guard timing != savedTiming, var command = wordCommand(untimed: false) else { return nil }
        command["keepSelection"] = .bool(true)
        return command
    }

    private func wordCommand(untimed: Bool) -> StudioSettings? {
        guard var command = trackCommand(), let focus = track?.focus, let timing, untimed || timing.canSave else { return nil }
        command["word"] = .number(Double(focus.index))
        command["leaveUntimed"] = .bool(untimed)
        command["revisit"] = .bool(true)
        command["start"] = .number(timing.start)
        command["end"] = .number(timing.end)
        return command
    }

    // MARK: Export

    func openURL(_ url: URL?) {
        guard let url else { return showError("The file is no longer available.") }
        gtk_show_uri(gtkTyped(window), url.absoluteString, UInt32(GDK_CURRENT_TIME))
    }

    func needsChoice(_ index: Int) -> Bool {
        guard let destination = outputPath(index) else { return false }
        let files = FileManager.default
        return files.fileExists(atPath: destination) || (try? files.destinationOfSymbolicLink(atPath: destination)) != nil
    }

    func export() { afterDirection { [weak self] in self?.beginExport() } }

    private func beginExport() {
        guard let api, let jobID, !exportIndices.isEmpty, !hasConflicts, !busy else { return }
        let output = Dictionary(uniqueKeysWithValues: exportIndices.compactMap { index in
            choices[index].map { (String(index), JSONValue.string($0)) }
        })
        var command: StudioSettings = ["jobId": .string(jobID), "protectOutputs": .bool(true), "outputs": .object(output),
                                       "retryFailed": .bool(retryExports), "renderer": settings["renderer"] ?? .string("automatic"),
                                       "outputDir": settings["outputDir"] ?? .null, "again": .bool(exportsAgain)]
        // The look on screen, whether or not its preview has been drawn.
        if track != nil {
            command.merge(liveCommand()) { _, value in value }
            command["track"] = .number(Double(trackIndex))
        }
        retryExports = false
        choices = [:]
        begin("render", command: command, api: api)
    }
}
