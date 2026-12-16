import AppKit
import AVFoundation
import Observation
import ProtokeCore
import UniformTypeIdentifiers

enum StudioStep: Int, CaseIterable {
    case files, look, sync, review

    var title: String {
        switch self {
        case .files: "Files"
        case .look: "Look"
        case .sync: "Sync"
        case .review: "Review & Export"
        }
    }

    var symbol: String {
        switch self {
        case .files: "music.note.list"
        case .look: "paintpalette"
        case .sync: "waveform"
        case .review: "film"
        }
    }
}

enum StudioSheet: String, Identifiable {
    case settings, stats, face, preview, diagnostics
    var id: String { rawValue }
}

@MainActor
@Observable
final class StudioModel {
    let service = NativeService()
    private(set) var api: StudioAPI?
    private(set) var defaults: StudioSettings = [:]
    var settings: StudioSettings = [:]
    var songs: [Song] = []
    var previewSongID: String?
    private var lookProofID: String?
    var outputChoices: [Int: String] = [:]
    var retryingExports = false
    var step: StudioStep = .files
    var sheet: StudioSheet?
    var alert: String?
    var startupError: String?
    var launching = false
    var working = false
    var requestingStop = false

    private(set) var job: Job?
    private(set) var batchID: String?
    private(set) var track: Track?
    private(set) var trackIndex = 0
    private var lastSavedWord: [Int: Int] = [:]
    private var manuallySelectedWord = false
    private var savedTiming: TimingDraft?

    var previousWordIndex: Int? {
        guard let track else { return nil }
        let adjacent = (track.focus?.index ?? track.words.count) - 1
        let previous = manuallySelectedWord ? adjacent : lastSavedWord[trackIndex] ?? adjacent
        return track.words.indices.contains(previous) ? previous : nil
    }

    var timing: TimingDraft?
    var cursor = 0.0
    var timelineCentre = 0.0
    var timelineSpan = max(1, UserDefaults.standard.object(forKey: "timelineSpan") as? Double ?? 6) {
        didSet { UserDefaults.standard.set(timelineSpan, forKey: "timelineSpan"); fittedSpan = nil }
    }
    private var fittedSpan: Double?
    var displaySpan: Double { min(max(0.001, duration), fittedSpan ?? timelineSpan) }
    var isFittingWord: Bool { fittedSpan != nil }
    var playbackRate: Float = 1 {
        didSet { if playing { player.rate = playbackRate } }
    }
    var vocals = false
    var playing = false
    var player = AVPlayer()
    var proof: AVPlayer?
    var gpuProof: RenderProof?
    var proofFallback: String?
    var visualOverride = false
    var intensity = 1.0
    var automationRevision = 0

    func selectAutomation(_ preset: String) {
        visualOverride = true
        settings["automationPreset"] = .string(preset)
        settings.removeValue(forKey: "automationRoutes")
        if preset == "reduced-motion" {
            motion["frame"] = .bool(false)
            motion["lights"] = .bool(false)
            motion["hue"] = .bool(false)
            settings["extremeMode"] = .bool(false)
        }
    }

    var directorSummary: String?

    /// Auto: a new seeded arrangement from the cached analysis (no recognition or acoustic inference).
    func redirect() async {
        guard let api, var command = trackCommand() else {
            settings["director"] = .bool(true)
            settings["directorSeed"] = .number(Double(Int.random(in: 1..<2_147_483_647)))
            directorSummary = "A new arrangement will be made when the song is prepared."
            return
        }
        for key in ["director", "directorIntensity", "directorCreativity", "directorAesthetic", "directorReducedMotion"] {
            if let value = settings[key] { command[key] = value }
        }
        command["regenerate"] = .bool(true)
        do {
            let response: DirectorResponse = try await api.request("api/studio/director", command)
            if let seed = response.settings["directorSeed"] { settings["directorSeed"] = seed }
            directorSummary = response.plan
            if gpuProof != nil { await preview() }
        } catch {
            directorSummary = error.localizedDescription
        }
    }

    func automation(_ action: String, fields: StudioSettings = [:]) async throws -> StudioSettings {
        guard let api, var command = trackCommand() else { return [:] }
        command.merge(fields) { _, value in value }
        return try await api.request("api/studio/\(action)", command)
    }

    func applyAutomation(_ action: String, routes: [StudioSettings]?, reset: Bool, name: String? = nil) async throws -> [String] {
        guard let api, var command = trackCommand() else { return [] }
        command["automationIntensity"] = .number(intensity)
        if let routes { command["automationRoutes"] = .array(routes.map(JSONValue.object)) }
        if reset { command["automationRoutes"] = .null }
        if let name { command["name"] = .string(name) }
        let response: AutomationResponse = try await api.request("api/studio/\(action)", command)
        if let patch = response.patch {
            gpuProof?.compositor.setAutomation(patch)
            automationRevision += 1
        }
        return response.patch?.unavailable ?? []
    }
    private var clock: Any?
    private var playbackEnd = Double.infinity
    var stats: Statistics?

    var pending: Int { job?.review.compactMap { $0?.remaining }.reduce(0, +) ?? 0 }
    var ffmpeg: Bool { defaults["ffmpeg"]?.flag == true }
    var motion: StudioSettings {
        get { settings["motionControls"]?.fields ?? defaults["motionDefaults"]?.fields ?? [:] }
        set { settings["motionControls"] = .object(newValue) }
    }
    var effects: StudioSettings { defaults["motionOptions"]?.fields ?? [:] }
    var duration: Double { track?.summary.duration ?? 0 }
    var canEditFiles: Bool { batchID == nil }
    var cover: String? { settings["cover"]?.text }
    var previewSong: Song? { songs.first { $0.id == previewSongID } ?? songs.first }
    var fileIssueCount: Int { songs.filter { fileIssue($0) != nil }.count }
    var exportIndices: [Int] {
        guard let job else { return [] }
        return job.review.indices.filter { index in
            guard let item = job.review[index], item.output != nil else { return false }
            return item.state == (retryingExports ? "failedRender" : "ready") || item.state == nil
        }
    }

    var unresolvedConflicts: Bool {
        exportIndices.contains { index in
            guard let path = job?.review[index]?.output else { return false }
            return outputExists(path) && outputChoices[index] == nil
        }
    }

    func outputExists(_ path: String) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: path) || (try? files.destinationOfSymbolicLink(atPath: path)) != nil
    }

    var exportCount: Int { exportIndices.filter { outputChoices[$0] != "skip" }.count }

    var canReviewTiming: Bool { ["review", "cancelled", "partial", "failed", "prepareCancelled"].contains(job?.status ?? "") }

    func fileIssue(_ song: Song) -> String? {
        let files = FileManager.default
        if !files.isReadableFile(atPath: song.audio) { return "Audio file unavailable" }
        if let art = song.cover ?? cover, !files.isReadableFile(atPath: art) { return "Artwork unavailable" }
        if let lyrics = song.lyrics, !files.isReadableFile(atPath: lyrics) { return "Lyric sheet unavailable" }
        return nil
    }
    var trackArtwork: URL? { batchID.map { api?.media($0, trackIndex, "art") } ?? nil }

    func connect() async {
        guard api == nil, !launching else { return }
        launching = true
        startupError = nil
        defer { launching = false }
        do {
            let client = try await service.start()
            let data: StudioSettings = try await client.request("api/defaults")
            defaults = data
            settings = data.filter { key, _ in !Self.catalogueKeys.contains(key) }
            if let renderer = UserDefaults.standard.string(forKey: "renderBackend") {
                settings["renderer"] = .string(renderer)
            }
            settings["motionControls"] = data["motionDefaults"]
            settings["reuseJson"] = .bool(true)
            api = client
        } catch {
            startupError = error.localizedDescription
            service.stop()
        }
    }

    func report(_ operation: () async throws -> Void) async {
        do { try await operation() }
        catch is CancellationError {}
        catch { alert = error.localizedDescription }
    }

    func addSongs(_ paths: [String]) async {
        guard let api, !working, canEditFiles, !paths.isEmpty else { return }
        working = true
        defer { working = false }
        await report {
            let response: Assets = try await api.request("api/assets", ["files": .strings(paths)])
            var seen = Set(songs.map(\.audio))
            songs.append(contentsOf: response.items.filter { seen.insert($0.audio).inserted })
        }
    }

    func addDropped(_ paths: [String]) async {
        for path in paths {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue {
                await addFolder(path)
            }
        }
        await addSongs(paths.filter { FilePicker.audio.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) })
    }

    func addFolder(_ path: String) async {
        guard let api else { return }
        await report {
            let response: StudioSettings = try await api.request("api/expand", [
                "kind": .string("audioFolder"), "path": .string(path)
            ])
            let files = response["paths"]?.array?.compactMap(\.text) ?? []
            if files.isEmpty {
                throw StudioAPI.Failure.request(response["error"]?.text ?? "No supported audio files.")
            }
            await addSongs(files)
        }
    }

    func changeStep(_ target: StudioStep) {
        guard !working, job?.running != true else { return }
        if step == .sync, target != .sync, timing != savedTiming {
            working = true
            pause()
            Task {
                defer { working = false }
                await report {
                    try await commitTiming()
                    step = target
                }
            }
            return
        }
        if target == .sync, !canReviewTiming || track == nil { return }
        if target == .review, job == nil { return }
        if target == .look, songs.isEmpty { return }
        if target != .sync { pause() }
        step = target
    }

    func prepare(recognise: Bool = true) async {
        guard let api, ffmpeg, !songs.isEmpty, fileIssueCount == 0, batchID == nil, !working else { return }
        working = true
        defer { working = false }
        await report {
            var command = settings
            command["tracks"] = .array(songs.map(\.input))
            command["interruptible"] = .bool(true)
            command["visualOverride"] = .bool(visualOverride)
            command["recognise"] = .bool(recognise)
            let response: JobID = try await api.request("api/studio/prepare", command)
            batchID = response.jobId
            step = .sync
            try await poll()
        }
    }

    func poll() async throws {
        guard let api, let batchID else { return }
        do {
            while true {
                let state: Job = try await api.request("api/status/\(batchID)")
                job = state
                guard state.running else { break }
                try await Task.sleep(for: .milliseconds(450))
            }
        } catch {
            // Keep the accepted job identifier available for a status retry.
            job = nil
            throw error
        }
        if job?.status == "review", let next = nextPending(after: -1)
            ?? job?.review.firstIndex(where: { $0?.state == "ready" }) {
            step = .sync
            try await loadTrack(next)
        } else {
            step = .review
        }
    }

    func nextPending(after index: Int) -> Int? {
        let pending = job?.review.enumerated().compactMap { index, summary in
            (summary?.remaining ?? 0) > 0 ? index : nil
        } ?? []
        return pending.first(where: { $0 > index }) ?? pending.first
    }

    func openTrack(_ index: Int) async {
        guard !working else { return }
        working = true
        defer { working = false }
        await report {
            try await commitTiming()
            try await loadTrack(index)
        }
    }

    func loadTrack(_ index: Int) async throws {
        guard let api, let batchID else { return }
        pause()
        let value: Track = try await api.request("api/studio/\(batchID)/\(index)/track")
        trackIndex = index
        intensity = value.settings["automationIntensity"]?.number ?? 1
        fittedSpan = nil
        vocals = value.vocalPreview && vocals
        manuallySelectedWord = false
        cursor = 0
        updateTrack(value)
        replaceAudio()
        step = .sync
    }

    func reloadTimingPresentation() async {
        guard let api, let batchID else { return }
        let index = trackIndex
        await report {
            let value: Track = try await api.request("api/studio/\(batchID)/\(index)/track")
            guard self.trackIndex == index else { return }
            var updated = value
            updated.visuals = track?.visuals
            updateTrack(updated, centreSelection: false)
        }
    }

    private func updateTrack(_ value: Track, centreSelection: Bool = true) {
        track = value
        timing = value.focus.map(TimingDraft.init)
        savedTiming = timing
        if centreSelection { fittedSpan = nil }
        if centreSelection, let draft = timing {
            seek(draft.start, exact: true)
            timelineCentre = (draft.end - draft.start <= displaySpan) ? (draft.start + draft.end) / 2 : draft.start
        }
    }

    var timelineWindow: ClosedRange<Double> {
        let span = displaySpan
        let first = min(max(0, timelineCentre - span / 2), max(0, duration - span))
        return first...(first + span)
    }

    func fitWord() {
        guard let timing else { return }
        fittedSpan = max(1, timing.end - timing.start + 0.6)
        timelineCentre = (timing.start + timing.end) / 2
    }

    func useChosenZoom() {
        fittedSpan = nil
        timelineCentre = timing?.start ?? cursor
    }

    func scrub(_ time: Double, centre: Bool = false) {
        pause()
        seek(time, exact: true)
        if centre { timelineCentre = cursor }
    }

    func editEdge(start: Bool, to time: Double, reveal: Bool = true) {
        if start { timing?.moveStart(to: time) }
        else { timing?.moveEnd(to: time) }
        if reveal, let timing {
            let edge = start ? timing.start : timing.end
            if !timelineWindow.contains(edge) { timelineCentre = edge }
        }
    }

    func commitTimingIfChanged() async {
        guard timing != savedTiming, !working else { return }
        working = true
        defer { working = false }
        await report { try await commitTiming() }
    }

    private func commitTiming() async throws {
        if timing != savedTiming {
            try await persistWord(untimed: false, advance: false)
        }
    }

    func selectWord(_ index: Int, keepPlayhead: Bool = false) async {
        guard let api, let track, track.canEditWords == true, track.words.indices.contains(index),
              var command = trackCommand(), !working, index != track.focus?.index else { return }
        let cursorBeforeSelection = cursor
        working = true
        pause()
        defer { working = false }
        await report {
            try await commitTiming()
            command["word"] = .number(Double(index))
            var selected: Track = try await api.request("api/studio/word-focus", command)
            selected.visuals = track.visuals
            manuallySelectedWord = true
            updateTrack(selected)
            if keepPlayhead { seek(cursorBeforeSelection, exact: true) }
        }
    }

    func saveWord(untimed: Bool) async {
        guard !working else { return }
        working = true
        pause()
        defer { working = false }
        await report { try await persistWord(untimed: untimed, advance: true) }
    }

    private func persistWord(untimed: Bool, advance: Bool) async throws {
        guard let api, let track, let focus = track.focus, let timing,
              var command = trackCommand(), untimed || timing.canSave else { return }
        command["word"] = .number(Double(focus.index))
        command["leaveUntimed"] = .bool(untimed)
        command["revisit"] = .bool(true)
        command["start"] = .number(timing.start)
        command["end"] = .number(timing.end)
        if !advance { command["keepSelection"] = .bool(true) }
        var saved: Track = try await api.request("api/studio/word", command)
        saved.visuals = track.visuals
        lastSavedWord[trackIndex] = focus.index
        if advance { manuallySelectedWord = false }
        updateTrack(saved, centreSelection: advance)
        try await refreshReview()
    }

    func refreshReview() async throws {
        guard let api, let batchID else { return }
        job = try await api.request("api/status/\(batchID)")
    }

    func recordPreviewFailure() async {
        guard let api else { return }
        let _: StudioSettings? = try? await api.request("api/diagnostics/event",
            ["code": .string("PREVIEW.RENDER_FAILED")])
    }

    func preview() async {
        guard let api, let batchID, var command = trackCommand(), !working else { return }
        pause()
        working = true
        defer { working = false }
        await report {
            command["position"] = .number(cursor)
            if let timing, timing.canSave, let focus = track?.focus {
                command["word"] = .number(Double(focus.index))
                command["revisit"] = .bool(true)
                command["start"] = .number(timing.start)
                command["end"] = .number(timing.end)
            }
            command["renderer"] = settings["renderer"]
            command["automationIntensity"] = .number(intensity)
            proofFallback = nil
            if settings["renderer"]?.text != "compatibility" {
                do {
                    let recipe: NativePreviewRecipe = try await api.request("api/studio/gpu-preview", command)
                    if let native = try RenderProof(recipe) {
                        proof = nil
                        gpuProof = native
                        sheet = .preview
                        return
                    }
                    proofFallback = recipe.fallback
                } catch {
                    proofFallback = "Using rendered preview. \(error.localizedDescription)"
                    await recordPreviewFailure()
                }
            }
            command["portableFallback"] = .bool(proofFallback != nil)
            do {
                let _: StudioSettings = try await api.request("api/studio/clip", command)
            } catch {
                if let reason = proofFallback {
                    throw StudioAPI.Failure.request(reason + " The rendered proof could not open this look. Retry Render Preview to initialise a fresh device.")
                }
                throw error
            }
            gpuProof = nil
            proof = AVPlayer(url: api.media(batchID, trackIndex, "preview", version: UUID().uuidString))
            sheet = .preview
            proof?.play()
        }
    }

    func render() async {
        guard let api, let batchID, !exportIndices.isEmpty,
              !unresolvedConflicts, !working else { return }
        working = true
        defer { working = false }
        await report {
            let choices = Dictionary(uniqueKeysWithValues: exportIndices.compactMap { index in
                outputChoices[index].map { (String(index), JSONValue.string($0)) }
            })
            let _: JobID = try await api.request("api/studio/render", [
                "jobId": .string(batchID), "protectOutputs": .bool(true), "outputs": .object(choices),
                "retryFailed": .bool(retryingExports), "renderer": settings["renderer"] ?? .string("automatic"),
                "track": .number(Double(trackIndex)), "automationIntensity": .number(intensity)
            ])
            retryingExports = false
            try await poll()
        }
    }

    func setPresentation(_ mode: String) async {
        guard let api, let batchID, !working else { return }
        working = true
        defer { working = false }
        await report {
            try await commitTiming()
            var value: Track = try await api.request("api/studio/presentation", [
                "jobId": .string(batchID), "track": .number(Double(trackIndex)), "mode": .string(mode),
                "word": track?.focus.map { .number(Double($0.index)) } ?? .null
            ])
            value.visuals = track?.visuals
            updateTrack(value, centreSelection: false)
        }
    }

    func setTimingSource(_ source: String) async {
        guard let api, let batchID, !working else { return }
        working = true
        defer { working = false }
        await report {
            try await commitTiming()
            var value: Track = try await api.request("api/studio/timing-source", [
                "jobId": .string(batchID), "track": .number(Double(trackIndex)), "source": .string(source)
            ])
            value.visuals = track?.visuals
            updateTrack(value, centreSelection: false)
            try await refreshReview()
        }
    }

    func stopRender() async {
        guard let api, let batchID, job?.running == true, job?.cancelRequested != true,
              !requestingStop else { return }
        requestingStop = true
        defer { requestingStop = false }
        await report {
            let _: JobID = try await api.request("api/studio/cancel", ["jobId": .string(batchID)])
        }
    }

    func retryPreparation(index: Int? = nil, cover: String? = nil) async {
        guard let api, let batchID, !working else { return }
        working = true
        defer { working = false }
        await report {
            var command: StudioSettings = ["jobId": .string(batchID)]
            if let index { command["track"] = .number(Double(index)) }
            if let cover { command["cover"] = .string(cover) }
            for key in ["engine", "mwCmd", "reuseJson"] { command[key] = settings[key] }
            let _: JobID = try await api.request("api/studio/retry-prepare", command)
            if let cover, let index, songs.indices.contains(index) { songs[index].cover = cover }
            try await poll()
        }
    }

    func previewLook(position: Double, includeStrobe: Bool = false) async {
        guard let api, let song = previewSong, fileIssue(song) == nil, !working else { return }
        working = true
        defer { working = false }
        await report {
            var command = settings
            command["tracks"] = .array([song.input])
            command["position"] = .number(position)
            command["previewStrobe"] = .bool(includeStrobe)
            let response: JobID = try await api.request("api/studio/look-clip", command)
            lookProofID = response.jobId
            proof = AVPlayer(url: api.media(response.jobId, 0, "preview"))
            sheet = .preview
            proof?.play()
        }
    }

    func closeProof() {
        proof?.pause()
        proof = nil
        gpuProof?.player.pause()
        gpuProof = nil
        proofFallback = nil
        if let api, let id = lookProofID {
            lookProofID = nil
            Task {
                let _: StudioSettings? = try? await api.request("api/studio/discard", ["jobId": .string(id)])
            }
        }
    }

    func reset(keepSongs: Bool) async {
        guard !working, job?.running != true else { return }
        working = true
        defer { working = false }
        await report {
            if let api, let batchID, job != nil {
                let _: StudioSettings = try await api.request("api/studio/discard", ["jobId": .string(batchID)])
            }
            pause()
            player.replaceCurrentItem(with: nil)
            track = nil
            outputChoices = [:]
            retryingExports = false
            lastSavedWord.removeAll()
            manuallySelectedWord = false
            timing = nil
            savedTiming = nil
            fittedSpan = nil
            batchID = nil
            job = nil
            if !keepSongs {
                visualOverride = false
                songs = []
            }
            step = keepSongs ? .look : .files
        }
    }

    func seek(_ time: Double, exact: Bool = false) {
        cursor = min(duration, max(0, time))
        let target = CMTime(seconds: cursor, preferredTimescale: 1000)
        if exact { player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) }
        else { player.seek(to: target) }
    }

    func replaceAudio() {
        guard let api, let batchID else { return }
        pause()
        let item = AVPlayerItem(url: api.media(batchID, trackIndex, vocals ? "vocals" : "audio"))
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        seek(cursor, exact: true)
        if clock == nil {
            clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) {
                [weak self] time in
                MainActor.assumeIsolated { self?.updatePlaybackTime(time.seconds) }
            }
        }
    }

    private func updatePlaybackTime(_ time: Double) {
        guard playing, time.isFinite else { return }
        cursor = min(duration, max(0, time))
        if cursor >= min(duration, playbackEnd) - 0.025 { pause() }
        if !timelineWindow.contains(cursor) { timelineCentre = cursor }
    }

    func togglePlayback(word: Bool = false) {
        if playing { pause(); return }
        if word, let timing {
            seek(max(0, timing.start - 0.4), exact: true)
            playbackEnd = timing.end + 0.5
        } else if cursor >= duration - 0.02 {
            seek(0, exact: true)
        }
        guard player.currentItem != nil else { return }
        player.playImmediately(atRate: playbackRate)
        playing = true
    }

    func pause() {
        player.pause()
        playing = false
        playbackEnd = .infinity
    }

    func loadStats() async {
        guard let api else { return }
        await report { stats = try await api.request("api/stats") }
    }

    func savePreset(_ name: String, look: String) async {
        guard let api else { return }
        await report { stats = try await api.request("api/stats/preset", ["name": .string(name), "look": .string(look)]) }
    }

    func applyLook(_ values: StudioSettings) {
        var safe = values
        if safe["automationPreset"] != nil {
            visualOverride = true
            settings.removeValue(forKey: "automationRoutes")
        }
        safe["extremeMode"] = .bool(false)
        settings.merge(safe) { _, selected in selected }
        if !songs.isEmpty { step = .look }
        sheet = nil
    }

    private func trackCommand() -> StudioSettings? {
        batchID.map { ["jobId": .string($0), "track": .number(Double(trackIndex))] }
    }

    private static let catalogueKeys: Set<String> = [
        "formats", "motionDefaults", "motionOptions", "engines", "separators", "facePlacements",
        "faceStyles", "faceExpressions", "faceDials", "facePlacementRatios", "fonts", "ffmpeg", "ffmpegHint"
    ]
}

enum FilePicker {
    static let audio = ["wav", "mp3", "m4a", "flac", "aiff", "aif", "ogg"]
    static let images = ["png", "jpg", "jpeg", "webp", "tif", "tiff"]
    static let lyrics = ["md", "txt", "rtf"]

    @MainActor
    static func choose(_ extensions: [String] = [], folders: Bool = false, multiple: Bool = false,
                       allowPackages: Bool = false) -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folders || allowPackages
        panel.canChooseFiles = !folders
        panel.allowsMultipleSelection = multiple
        if !folders && !allowPackages {
            panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        }
        return panel.runModal() == .OK ? panel.urls.map { $0.resolvingSymlinksInPath().path } : []
    }
}
