import CGtk
import Foundation
import ProtokeCore

enum Stage: String, CaseIterable {
    case files = "Files"
    case look = "Look"
    case sync = "Sync"
    case review = "Review & Export"
}

enum LookSection: String, CaseIterable {
    case lyrics = "Lyrics"
    case motion = "Motion & Light"
    case audio = "Face & Audio"
    case music = "Music"
}

final class LinuxStudio {
    let window: Widget
    let body: Widget
    let steps: Widget
    let footer: Widget
    let notice: Widget
    let statsButton: Widget
    private var service: StudioService?
    var api: StudioAPI? { service?.api }
    var stage: Stage = .files
    var lookSection: LookSection = .lyrics
    var previewSongID: String?
    var previewPosition = "0"
    private var lookPreviewID: String?
    var defaults: StudioSettings = [:]
    var gpuCapabilities: StudioSettings = [:]
    var skipRecognition = false
    var restoreSongAutomation = true
    var settings: StudioSettings = [:]
    var songs: [Song] = []
    var job: Job?
    var jobID: String?
    var track: Track?
    var trackIndex = 0
    var choices: [Int: String] = [:]
    var playback: SyncPlayback?
    var playbackRate = 1.0
    var timeline: SyncTimeline?
    var liveRenderer: PreviewRenderer?
    var liveFrame: PreviewFrame?
    var liveAspect = 16.0 / 9
    var liveIntensity = 1.0
    var liveSoftware = false
    var liveRevision = 0
    var liveSequence = 0
    var liveDropped = 0
    var livePending = false
    var liveOpening = false
    var livePatch: JSONValue?
    var cursor = 0.0
    var timelineCentre = 0.0
    var timelineSpan = max(1, UserDefaults.standard.object(forKey: "timelineSpan") as? Double ?? 6) {
        didSet { UserDefaults.standard.set(timelineSpan, forKey: "timelineSpan") }
    }
    var timing: TimingDraft?
    private var savedTiming: TimingDraft?
    var duration: Double { track?.summary.duration ?? 0 }
    var timelineWindow: ClosedRange<Double> {
        let length = max(0.001, duration)
        let span = min(timelineSpan, length)
        let first = min(max(0, timelineCentre - span / 2), length - span)
        return first...(first + span)
    }
    var busy = false
    var cancelling = false
    var error: String?
    var ffmpeg: Bool { defaults["ffmpeg"]?.flag == true }
    var pending: Int { job?.review.reduce(0) { $0 + ($1?.remaining ?? 0) } ?? 0 }
    var awaitingStatus = false
    var locked: Bool { busy || awaitingStatus || job?.running == true }
    var editable: Bool { jobID == nil }
    var readyOutputs: [Int] {
        guard let job else { return [] }
        return job.review.indices.filter { job.review[$0]?.state == "ready" }
    }
    var failedOutputs: [Int] {
        guard let job else { return [] }
        return job.review.indices.filter { job.review[$0]?.state == "failedRender" }
    }
    var retryExports = false
    var exportIndices: [Int] { retryExports ? failedOutputs : readyOutputs }

    static let audio = ["wav", "mp3", "m4a", "flac", "aiff", "aif", "ogg"]
    static let images = ["png", "jpg", "jpeg", "webp", "tif", "tiff"]
    static let lyrics = ["md", "txt", "rtf"]

    init(application: UnsafeMutablePointer<GtkApplication>, audio: [String]) {
        window = gtk_application_window_new(application)
        body = vertical()
        steps = horizontal()
        footer = horizontal()
        notice = textLabel("", wrap: true)
        statsButton = gtk_button_new_with_label("Stats")!
        let layout = vertical(10)
        let toolbar = gtk_header_bar_new()!
        gtk_header_bar_set_title_widget(gtkOpaque(toolbar), heading("Protoke", style: "title"))
        gtk_header_bar_pack_end(gtkOpaque(toolbar), statsButton)
        gtk_header_bar_pack_end(gtkOpaque(toolbar), button("Diagnostics…") { [weak self] in self?.showDiagnostics() })
        onSignal(statsButton, "clicked") { [weak self] in
            if let self, let api { StatsPanel(studio: self, api: api).present() }
        }
        gtk_window_set_titlebar(gtkTyped(window), toolbar)
        gtk_window_set_title(gtkTyped(window), "Protoke")
        gtk_window_set_default_size(gtkTyped(window), 990, 700)
        gtk_window_set_child(gtkTyped(window), layout)
        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(gtkOpaque(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(gtkOpaque(scroll), body)
        gtk_widget_set_vexpand(scroll, 1)
        margin(steps, 12)
        margin(body, 16)
        margin(footer, 12)
        gtk_widget_set_margin_start(notice, 16)
        gtk_widget_set_margin_end(notice, 16)
        gtk_widget_add_css_class(notice, "error")
        append(layout, steps, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), scroll, notice,
               gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), footer)
        gtk_window_present(gtkTyped(window))
        connect(audio)
    }

    private func connect(_ audio: [String]) {
        run({
            let env = ProcessInfo.processInfo.environment
            let root = URL(fileURLWithPath: env["PROTOKE_BACKEND"] ?? FileManager.default.currentDirectoryPath,
                           isDirectory: true)
            guard FileManager.default.isReadableFile(atPath: root.appendingPathComponent("app.py").path) else {
                throw StudioAPI.Failure.request("The render service was not found. Run linux/start.sh from the Protoke checkout.")
            }
            let candidates: [String]
            if let python = env["PROTOKE_PYTHON"] { candidates = [python] }
            else {
                candidates = [root.appendingPathComponent(".venv/bin/python").path] +
                    (env["PATH"] ?? "/usr/local/bin:/usr/bin:/bin").split(separator: ":").map {
                        String($0) + "/python3"
                    }
            }
            guard let python = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw StudioAPI.Failure.request("Install Python 3.10 or later, or set PROTOKE_PYTHON to your interpreter.")
            }
            let service = try await StudioService.launch(backend: root, python: URL(fileURLWithPath: python))
            let defaults: StudioSettings = try await service.api.request("api/defaults")
            let graphics: StudioSettings = try await service.api.request("api/render-capabilities")
            return (service, defaults, graphics)
        }) { [weak self] result in
            guard let self else { return }
            self.service = result.0
            defaults = result.1
            gpuCapabilities = result.2
            for key in ["format", "font", "sizeMode", "engine", "waveform", "separateVocals",
                        "accent", "active", "inactive", "lyricPalette", "partyEffect", "bpm", "extremeMode",
                        "faceExpression", "facePlacement", "faceStyle", "faceColor", "faceColumns", "faceGlow",
                        "faceScale", "faceMotion", "faceBlink", "faceVocals", "renderer", "automationPreset",
                        "acousticQuality", "stemMode", "automationIntensity"] {
                settings[key] = defaults[key]
            }
            settings["motionControls"] = defaults["motionDefaults"]
            settings["reuseJson"] = .bool(true)
            if !audio.isEmpty {
                addAudio(audio.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
            }
        }
    }

    func applyLook(_ values: StudioSettings) {
        guard editable, !locked else { return }
        settings.removeValue(forKey: "automationRoutes")
        settings.merge(values) { _, selected in selected }
        if values["automationPreset"] != nil { restoreSongAutomation = false }
        settings["extremeMode"] = .bool(false)
        if !songs.isEmpty { stage = .look }
        refresh()
    }

    func run<Value>(_ operation: @escaping () async throws -> Value, next: @escaping (Value) -> Void) {
        guard !busy else { return }
        busy = true
        showError(nil)
        refresh()
        Task.detached { [weak self] in
            let result: Result<Value, Error>
            do { result = .success(try await operation()) }
            catch { result = .failure(error) }
            onGTK { [weak self] in
                guard let self else { return }
                self.busy = false
                switch result {
                case .success(let value): next(value)
                case .failure(let error):
                    self.cancelling = false
                    self.showError(error.localizedDescription)
                }
                self.refresh()
            }
        }
    }

    func showError(_ message: String?) {
        error = message
        gtk_label_set_text(gtkOpaque(notice), message ?? "")
        gtk_widget_set_visible(notice, message == nil ? 0 : 1)
    }

    func addAudio(_ paths: [String]) {
        guard let api, !paths.isEmpty else { return }
        run({ try await api.request("api/assets", ["files": .strings(paths)], as: Assets.self) }) { [weak self] assets in
            self?.appendSongs(assets.items)
        }
    }

    func addFolder(_ path: String) {
        guard let api else { return }
        run({
            let response: StudioSettings = try await api.request("api/expand", ["path": .string(path), "kind": .string("audioFolder")])
            let paths = response["paths"]?.array?.compactMap(\.text) ?? []
            guard !paths.isEmpty else {
                throw StudioAPI.Failure.request(response["error"]?.text ?? "No supported audio files.")
            }
            return try await api.request("api/assets", ["files": .strings(paths)], as: Assets.self)
        }) { [weak self] assets in
            self?.appendSongs(assets.items)
        }
    }

    private func appendSongs(_ list: [Song]) {
        var seen = Set(songs.map(\.id))
        let usable = list.filter {
            Self.audio.contains(URL(fileURLWithPath: $0.audio).pathExtension.lowercased()) &&
                FileManager.default.isReadableFile(atPath: $0.audio)
        }
        songs.append(contentsOf: usable.filter { seen.insert($0.id).inserted })
        if usable.isEmpty { showError("No readable audio files were selected.") }
    }

    func hasArtwork(_ song: Song) -> Bool {
        guard let path = song.cover ?? settings["cover"]?.text else { return false }
        return FileManager.default.isReadableFile(atPath: path)
    }

    var previewSong: Song? { songs.first { $0.id == previewSongID } ?? songs.first }

    var canAudition: Bool {
        guard let song = previewSong else { return false }
        return ffmpeg && editable && !busy && hasArtwork(song)
            && FileManager.default.isReadableFile(atPath: song.audio)
    }

    func auditionLook(includeStrobe: Bool) {
        guard let api, let song = previewSong, canAudition else { return }
        guard let position = parseStudioTime(previewPosition) else {
            showError("Enter a preview position in seconds or minutes:seconds.")
            return
        }
        var command = settings
        command["tracks"] = .array([song.input])
        command["position"] = .number(position)
        command["previewStrobe"] = .bool(includeStrobe)
        let previous = lookPreviewID
        run({
            let result: JobID = try await api.request("api/studio/look-clip", command)
            if let previous {
                let _: StudioSettings? = try? await api.request("api/studio/discard", ["jobId": .string(previous)])
            }
            return result
        }) { [weak self] result in
            self?.lookPreviewID = result.jobId
            self?.openURL(api.media(result.jobId, 0, "preview"))
        }
    }

    func changeStage(_ stage: Stage) {
        if self.stage == .sync, stage != .sync {
            guard timeline?.readEntries() != false else { return }
            if commitTiming(then: stage) { return }
        }
        self.stage = stage
        refresh()
    }

    @discardableResult
    func commitTiming(then stage: Stage = .sync) -> Bool {
        guard let command = editedWordCommand(), let api, let jobID, !busy else { return false }
        run({
            let updated: Track = try await api.request("api/studio/word", command)
            let status: Job = try await api.request("api/status/\(jobID)")
            return (updated, status)
        }) { [weak self] updated, status in
            guard let self else { return }
            updateTrack(updated, preservingWaveform: true, centreSelection: false)
            job = status
            self.stage = stage
        }
        return true
    }

    func prepare() {
        guard let api, ffmpeg, !songs.isEmpty, songs.allSatisfy(hasArtwork) else { return }
        var command = settings
        command["tracks"] = .array(songs.map(\.input))
        command["interruptible"] = .bool(true)
        command["visualOverride"] = .bool(!restoreSongAutomation)
        command["recognise"] = .bool(!skipRecognition)
        changeStage(.sync)
        begin("prepare", command: command, api: api)
    }

    private func begin(_ action: String, command: StudioSettings, api: StudioAPI) {
        run({ try await api.request("api/studio/\(action)", command, as: JobID.self) }) { [weak self] result in
            self?.jobID = result.jobId
            self?.awaitingStatus = true
            self?.poll(result.jobId, follow: true)
        }
    }

    func poll(_ id: String, follow: Bool) {
        guard let api else { return }
        Task.detached { [weak self] in
            while !Task.isCancelled {
                do {
                    let status: Job = try await api.request("api/status/\(id)")
                    onGTK { [weak self] in
                        guard let self, self.jobID == id else { return }
                        self.job = status
                        self.awaitingStatus = false
                        if !status.running {
                            self.cancelling = false
                            if follow { self.finished(status) }
                        }
                        self.refresh()
                    }
                    guard follow, status.running else { break }
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    onGTK { [weak self] in
                        guard let self, self.jobID == id else { return }
                        self.awaitingStatus = false
                        self.showError(error.localizedDescription)
                        self.refresh()
                    }
                    break
                }
            }
        }
    }

    private func finished(_ status: Job) {
        if status.status == "review",
           let next = status.review.firstIndex(where: { ($0?.remaining ?? 0) > 0 }) {
            openTrack(next)
        } else {
            stage = .review
        }
    }

    func cancel() {
        guard let api, let jobID, !cancelling else { return }
        cancelling = true
        run({ try await api.request("api/studio/cancel", ["jobId": .string(jobID)], as: JobID.self) }) { _ in }
    }

    func reset(keepSongs: Bool) {
        guard let api, let jobID else { return }
        run({ try await api.request("api/studio/discard", ["jobId": .string(jobID)], as: StudioSettings.self) }) { [weak self] _ in
            guard let self else { return }
            playback = nil
            track = nil
            timing = nil
            savedTiming = nil
            job = nil
            self.jobID = nil
            choices = [:]
            retryExports = false
            if !keepSongs { songs = [] }
            stage = .files
        }
    }

    func openTrack(_ index: Int) {
        guard let api, let jobID else { return }
        closeLivePreview()
        playback = nil
        track = nil
        timing = nil
        savedTiming = nil
        stage = .sync
        run({ try await api.request("api/studio/\(jobID)/\(index)/track", as: Track.self) }) { [weak self] track in
            guard let self else { return }
            self.trackIndex = index
            cursor = 0
            timelineCentre = 0
            updateTrack(track)
        }
    }

    func selectWord(_ index: Int) {
        guard let api, let jobID, let track, track.canEditWords == true, track.words.indices.contains(index),
              index != track.focus?.index, timeline?.readEntries() != false else { return }
        let edit = editedWordCommand()
        let command = trackCommand(jobID).merging(["word": .number(Double(index))]) { _, new in new }
        run({
            if let edit {
                let _: Track = try await api.request("api/studio/word", edit)
            }
            let selected: Track = try await api.request("api/studio/word-focus", command)
            let status: Job? = if edit != nil { try await api.request("api/status/\(jobID)") } else { nil }
            return (selected, status)
        }) { [weak self] selected, status in
            guard let self else { return }
            updateTrack(selected, preservingWaveform: true)
            if let status { job = status }
        }
    }

    private func updateTrack(_ updated: Track, preservingWaveform: Bool = false, centreSelection: Bool = true) {
        var updated = updated
        if preservingWaveform { updated.visuals = track?.visuals }
        track = updated
        timing = updated.focus.map(TimingDraft.init)
        savedTiming = timing
        if centreSelection, let timing {
            cursor = timing.start
            timelineCentre = timing.end - timing.start <= timelineSpan ? (timing.start + timing.end) / 2 : timing.start
        }
    }

    private func editedWordCommand() -> StudioSettings? {
        guard timing != savedTiming, var command = wordCommand(untimed: false) else { return nil }
        command["keepSelection"] = .bool(true)
        return command
    }

    private func wordCommand(untimed: Bool) -> StudioSettings? {
        guard let jobID, let focus = track?.focus, let timing, untimed || timing.canSave else { return nil }
        var command = trackCommand(jobID)
        command["word"] = .number(Double(focus.index))
        command["leaveUntimed"] = .bool(untimed)
        command["revisit"] = .bool(true)
        command["start"] = .number(timing.start)
        command["end"] = .number(timing.end)
        return command
    }

    func saveWord(untimed: Bool) {
        guard let api, let jobID, untimed || timeline?.readEntries() != false,
              let command = wordCommand(untimed: untimed) else { return }
        run({
            let saved: Track = try await api.request("api/studio/word", command)
            let status: Job = try await api.request("api/status/\(jobID)")
            return (saved, status)
        }) { [weak self] saved in
            self?.updateTrack(saved.0, preservingWaveform: true)
            self?.job = saved.1
        }
    }

    func previewWord() {
        guard let api, let jobID, timeline?.readEntries() != false else { return }
        var command = trackCommand(jobID)
        command["position"] = .number(min(cursor, max(0, duration - 0.001)))
        if let focus = track?.focus, let timing, timing.canSave {
            command["word"] = .number(Double(focus.index))
            command["revisit"] = .bool(true)
            command["start"] = .number(timing.start)
            command["end"] = .number(timing.end)
        }
        run({ try await api.request("api/studio/clip", command, as: StudioSettings.self) }) { [weak self] _ in
            self?.openURL(api.media(jobID, self?.trackIndex ?? 0, "preview", version: UUID().uuidString))
        }
    }

    func openURL(_ url: URL) {
        gtk_show_uri(gtkTyped(window), url.absoluteString, UInt32(GDK_CURRENT_TIME))
    }

    func needsChoice(_ index: Int) -> Bool {
        guard let destination = job?.review[index]?.output else { return false }
        let files = FileManager.default
        return files.fileExists(atPath: destination) ||
            (try? files.destinationOfSymbolicLink(atPath: destination)) != nil
    }

    func export() {
        guard let api, let jobID, !exportIndices.isEmpty,
              exportIndices.allSatisfy({ !needsChoice($0) || choices[$0] != nil }) else { return }
        let output = Dictionary(uniqueKeysWithValues: exportIndices.compactMap { index in
            choices[index].map { (String(index), JSONValue.string($0)) }
        })
        begin("render", command: ["jobId": .string(jobID), "protectOutputs": .bool(true),
                                  "outputs": .object(output), "retryFailed": .bool(retryExports)], api: api)
    }

    func retryPreparation() {
        guard let api, let jobID else { return }
        begin("retry-prepare", command: ["jobId": .string(jobID)], api: api)
    }

    private func trackCommand(_ jobID: String) -> StudioSettings {
        ["jobId": .string(jobID), "track": .number(Double(trackIndex))]
    }
}
