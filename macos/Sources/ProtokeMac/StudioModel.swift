import SwiftUI
import AppKit
import AVFoundation
import Observation
import ProtokeBackend
import ProtokeCore
import ProtokeProject
import UniformTypeIdentifiers

enum StudioStep: Int, CaseIterable {
    case files, look, sync, review

    var title: String {
        switch self {
        case .files: "Media"
        case .look: "Studio"
        case .sync: "Sync"
        case .review: "Export"
        }
    }

    var symbol: String {
        switch self {
        case .files: "music.note.list"
        case .look: "paintpalette"
        case .sync: "waveform"
        case .review: "square.and.arrow.up"
        }
    }

    /// Workspace order in the toolbar: what a song needs, then timing, then
    /// the creative stage, then the file.
    static let workspaces: [StudioStep] = [.files, .sync, .look, .review]
}

enum StudioSheet: String, Identifiable {
    case settings, stats, face, preview, diagnostics, relink, importing
    var id: String { rawValue }
}

@MainActor
@Observable
final class StudioModel {
    let service = NativeService()
    private(set) var api: StudioClient?
    private(set) var defaults: StudioSettings = [:]
    var settings: StudioSettings = [:]
    var songs: [Song] = []
    /// Masters of projects imported from a folder, by real path.
    var projectImports: [String: URL] = [:]
    var previewSongID: String?
    var outputChoices: [Int: String] = [:]
    var retryingExports = false
    var step: StudioStep = .files
    var sheet: StudioSheet?
    var importing = ImportDraft()
    /// The project that is waiting for files that moved.
    var relinking: (manifest: URL, missing: [ProjectRelink.Missing])?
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
    var experimentalWordSounds = false
    var playing = false
    var player = AVPlayer()
    var proof: AVPlayer?
    var gpuProof: RenderProof?
    var proofFallback: String?
    var visualOverride = false
    /// The permanent preview's state. None of these are project settings.
    var previewLoading = false
    var previewIssue: String?
    var focusPreview = false
    /// How finely the live preview is drawn: 0 follows the computer, 1 is the window's own pixels. Kept for the person, not the song.
    var previewScale = UserDefaults.standard.double(forKey: "previewScale") { didSet { UserDefaults.standard.set(previewScale, forKey: "previewScale") } }
    var facePresets: [FacePreset] = []
    @ObservationIgnored var previewRequest: Task<Void, Never>?
    @ObservationIgnored let previewRequests = RequestCoalescer()
    @ObservationIgnored var lookDebounce: Task<Void, Never>?
    @ObservationIgnored var directionDebounce: Task<Void, Never>?
    /// The look and direction values the current preview was built from.
    @ObservationIgnored var appliedLook: StudioSettings = [:]
    @ObservationIgnored var appliedDirection: StudioSettings = [:]
    var intensity = 1.0
    /// The open song still carries a retired musical preset.
    var olderAutomation = false

    var directorSummary: String?
    private let directorKeys = WorkspaceRules.directorKeys
    private let compositionKeys = WorkspaceRules.compositionKeys

    /// Auto: a new seeded arrangement from the cached analysis (no recognition or acoustic inference).
    func redirect(regenerate: Bool = true, previewPosition: Double? = nil, profile: String? = nil) async {
        guard !working else { return }
        guard let api, var command = trackCommand() else {
            guard regenerate else { return }
            settings["director"] = .bool(true)
            settings["directorSeed"] = .number(Double(Int.random(in: 1..<2_147_483_647)))
            directorSummary = "A new arrangement will be made when the song is prepared."
            return
        }
        for key in directorKeys + compositionKeys + Self.visorKeys {
            if let value = settings[key] { command[key] = value }
        }
        working = true
        defer { working = false }
        command["regenerate"] = .bool(regenerate)
        if let profile { command["applyProfile"] = .string(profile) }
        do {
            let began = ProcessInfo.processInfo.systemUptime
            let response: DirectorResponse = try await api.request("api/studio/director", command)
            let seconds = ProcessInfo.processInfo.systemUptime - began
            recordRequest(kind: regenerate ? "regenerate" : "direction", server: seconds, total: seconds)
            for key in directorKeys + compositionKeys + Self.visorKeys {
                if let value = response.settings[key] { settings[key] = value }
            }
            directorSummary = response.plan
            appliedDirection = liveDirection
        } catch {
            directorSummary = error.localizedDescription
            return
        }
        // Direction is regenerated from cached evidence. The preview then
        // takes the new recipe; recognition and acoustic analysis do not run.
        _ = previewPosition
        schedulePreview(after: .zero)
    }

    func selectDirectorProfile(_ name: String, previewPosition: Double? = nil) async {
        guard WorkspaceRules.directorProfiles[name] != nil else { return }
        WorkspaceRules.applyDirectorProfile(name, to: &settings)
        if track != nil { await redirect(regenerate:false,previewPosition:previewPosition,profile:name) }
    }

    func directorLock(_ choice: String) -> Binding<Bool> {
        Binding(get:{ self.settings["directorLocks"]?.array?.contains(.string(choice)) == true },
                set:{ active in
                    var locks = Set(self.settings["directorLocks"]?.array?.compactMap(\.text) ?? [])
                    if active { locks.insert(choice) } else { locks.remove(choice) }
                    self.settings["directorLocks"] = .array(locks.sorted().map(JSONValue.string))
                })
    }

    func replaceArtwork(_ path: String?) async {
        guard !working, let api, var command = trackCommand() else { return }
        working = true
        defer { working = false }
        command["cover"] = path.map(JSONValue.string) ?? .null
        await report {
            let response: StudioSettings = try await api.request("api/studio/artwork", command)
            directorSummary = response["plan"]?.text
            schedulePreview(after: .zero)
        }
    }

    /// Takes a retired musical preset out of the open song.
    func removeOlderAutomation() async {
        guard let api, var command = trackCommand() else { return }
        command["preset"] = .string("off")
        await report {
            let _: StudioSettings = try await api.request("api/studio/automation-switch", command)
            olderAutomation = false
            schedulePreview(after: .zero)
        }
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
    /// Whether the song in the preview has a picture of its own, or one shared by all songs.
    var hasArtwork: Bool { (previewSong?.cover ?? cover) != nil }
    var previewSong: Song? { songs.first { $0.id == previewSongID } ?? songs.first }
    var fileIssueCount: Int { songs.filter { fileIssue($0) != nil }.count }
    var exportIndices: [Int] {
        guard let job else { return [] }
        func songs(_ states: [String]) -> [Int] {
            job.review.indices.filter { index in
                guard let item = job.review[index], item.output != nil else { return false }
                return item.state.map(states.contains) ?? true
            }
        }
        if retryingExports { return songs(["failedRender"]) }
        // Once every song has its video, they may all get another one.
        let waiting = songs(["ready"])
        return waiting.isEmpty && !job.running ? songs(["exported", "skipped"]) : waiting
    }

    /// Whether the next export makes videos again that are there already.
    var exportsAgain: Bool { !retryingExports && !exportIndices.isEmpty && exportIndices.allSatisfy { ["exported", "skipped"].contains(job?.review[$0]?.state) } }

    /// Where a song's video goes: the folder on screen, or beside the song.
    func outputPath(_ index: Int) -> String? {
        guard let known = job?.review[index]?.output else { return nil }
        let folder = settings["outputDir"]?.text ?? (songs.indices.contains(index) ? URL(fileURLWithPath: songs[index].audio).deletingLastPathComponent().path : nil)
        return folder.map { URL(fileURLWithPath: $0).appendingPathComponent(URL(fileURLWithPath: known).lastPathComponent).path } ?? known
    }

    var unresolvedConflicts: Bool {
        exportIndices.contains { index in
            guard let path = outputPath(index) else { return false }
            return outputExists(path) && outputChoices[index] == nil
        }
    }

    func outputExists(_ path: String) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: path) || (try? files.destinationOfSymbolicLink(atPath: path)) != nil
    }

    var exportCount: Int { exportIndices.filter { outputChoices[$0] != "skip" }.count }

    var canReviewTiming: Bool { ["review", "done", "cancelled", "partial", "failed", "prepareCancelled"].contains(job?.status ?? "") }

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
            let client = await service.start()
            let data: StudioSettings = try await client.request("api/defaults")
            defaults = data
            settings = data.filter { key, _ in !Self.catalogueKeys.contains(key) }
            if let renderer = UserDefaults.standard.string(forKey: "renderBackend") {
                settings["renderer"] = .string(renderer)
            }
            settings["motionControls"] = data["motionDefaults"]
            if var quiet = settings["motionControls"]?.fields {
                quiet["lights"] = .bool(false)
                settings["motionControls"] = .object(quiet)
            }
            settings["reuseJson"] = .bool(true)
            api = client
            service.opened()
        } catch {
            startupError = error.localizedDescription
            service.stop()
        }
    }

    /// Setting up or removing a model changes which recognisers can run.
    func refreshEngines() async {
        guard let api else { return }
        await report {
            let fresh: StudioSettings = try await api.request("api/defaults")
            for key in ["engines", "wordSoundsAvailable", "wordSoundsNeeds"] { defaults[key] = fresh[key] }
        }
    }

    func report(_ operation: () async throws -> Void) async {
        do { try await operation() }
        catch is CancellationError {}
        catch { alert = error.localizedDescription }
    }

    /// Asks what files are before they become songs.
    func importFiles(_ paths: [String] = [], mode: ImportPlan.Mode = .single, source: ImportPlan.Source = .master) {
        guard api != nil, !working, canEditFiles else { return }
        importing = ImportDraft(mode: mode, source: source, paths: paths)
        sheet = .importing
    }

    func add(_ found: [Song]) {
        var seen = Set(songs.map(\.audio))
        let new = found.filter { seen.insert($0.audio).inserted }
        songs.append(contentsOf: new)
        if let first = new.first { previewSongID = first.id }
        if new.isEmpty { alert = "This song is already in the queue." }
    }

    /// A file for the song on screen, chosen by hand.
    func choose(_ asset: Song.Asset, for id: String? = nil) {
        guard let index = songs.firstIndex(where: { $0.id == id ?? previewSong?.id }) else { return }
        guard let path = FilePicker.choose(asset == .cover ? FilePicker.images : asset == .lyrics ? FilePicker.lyrics : FilePicker.audio).first else { return }
        songs[index].choose(asset, path)
    }

    func addSongs(_ paths: [String]) async {
        guard api != nil, !working, canEditFiles, !paths.isEmpty else { return }
        for path in paths {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            if await asksForMissingFiles(projectImports[ProjectManifest.realPath(path)] ?? folder.appendingPathComponent(ProjectManifest.fileName)) { return }
        }
        working = true
        defer { working = false }
        await report {
            // Native discovery: no service round-trip. Hashing a project's master
            // can take a moment, so it runs off the main actor.
            let imports = projectImports
            let found = try await Task.detached(priority: .userInitiated) {
                try paths.map { path -> Song in
                    Song(try TrackDiscovery.assets(for: path, imports: imports))
                }
            }.value
            var seen = Set(songs.map(\.audio))
            songs.append(contentsOf: found.filter { seen.insert($0.audio).inserted })
        }
    }

    func addDropped(_ paths: [String]) async {
        var folders: [String] = []
        for path in paths {
            // A project is its folder, whichever of the two was dropped.
            if (path as NSString).lastPathComponent == ProjectManifest.fileName { await addFolder((path as NSString).deletingLastPathComponent); continue }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { continue }
            if TrackDiscovery.isFile(path + "/" + ProjectManifest.fileName) { await addFolder(path) } else { folders.append(path) }
        }
        let audio = paths.filter { FilePicker.audio.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
        // One file is one song. Anything else is asked about.
        if folders.isEmpty, audio.count == 1 { return await addSongs(audio) }
        if !(folders + audio).isEmpty { return importFiles(folders + audio, mode: .batch) }
        // Artwork and lyrics go to the song on screen.
        for path in paths {
            let kind = URL(fileURLWithPath: path).pathExtension.lowercased()
            guard let index = songs.firstIndex(where: { $0.id == previewSong?.id }) else { return }
            if FilePicker.images.contains(kind) { songs[index].choose(.cover, path) } else if FilePicker.lyrics.contains(kind) { songs[index].choose(.lyrics, path) }
        }
    }

    /// Asks for the files a project is missing instead of refusing to open it.
    private func asksForMissingFiles(_ manifest: URL) async -> Bool {
        guard TrackDiscovery.isFile(manifest.path),
              let missing = try? await Task.detached(priority: .userInitiated, operation: { try ProjectRelink.missing(in: manifest) }).value, !missing.isEmpty else { return false }
        relinking = (manifest, missing)
        sheet = .relink
        return true
    }

    /// A file the person pointed out. The rest of the project's files are looked for beside it.
    func locate(_ asset: String, at file: String) async throws {
        guard let manifest = relinking?.manifest else { return }
        let missing = try await Task.detached(priority: .userInitiated) { try ProjectRelink.locate(asset, at: file, in: manifest) }.value
        relinking = (manifest, missing)
        guard missing.isEmpty else { return }
        sheet = nil
        relinking = nil
        await addFolder(manifest.deletingLastPathComponent().path)
    }

    func addFolder(_ path: String) async {
        guard api != nil else { return }
        if await asksForMissingFiles(URL(fileURLWithPath: path).appendingPathComponent(ProjectManifest.fileName)) { return }
        await report {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else {
                throw StudioAPI.Failure.request("No such file or folder: \(path)")
            }
            guard directory.boolValue else { throw StudioAPI.Failure.request("That path is not a folder.") }
            let (files, project) = try await Task.detached(priority: .userInitiated) { try TrackDiscovery.scanFolder(path) }.value
            if let project, let master = files.first {
                // A referenced project's master lives elsewhere; remember who owns it.
                projectImports[ProjectManifest.realPath(master)] = project
                if projectImports.count > 64, let oldest = projectImports.keys.first { projectImports[oldest] = nil }
                Locations.rememberProject(project)
            }
            if files.isEmpty { throw StudioAPI.Failure.request("No supported audio files.") }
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
        if target == .look, songs.isEmpty && track == nil { return }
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
            if recognise && experimentalWordSounds && defaults["wordSoundsAvailable"]?.flag == true {
                command["experimentalWordSounds"] = .bool(true)
            }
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
            // Uncertain words go to Sync first; otherwise the song is ready
            // for the creative stage.
            try await loadTrack(next, reveal: pending > 0 ? .sync : .look)
        } else if job?.rendering == true || job?.preparing != true {
            step = .review
        } else {
            step = .files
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
        await settleDirection()
        working = true
        defer { working = false }
        await report {
            try await commitTiming()
            try await loadTrack(index)
        }
    }

    func loadTrack(_ index: Int, reveal: StudioStep = .sync) async throws {
        guard let api, let batchID else { return }
        pause()
        try await commitLook()
        let value: Track = try await api.request("api/studio/\(batchID)/\(index)/track")
        trackIndex = index
        intensity = value.settings["automationIntensity"]?.number ?? 1
        olderAutomation = WorkspaceRules.hasOlderAutomation(value.settings)
        // Every song keeps its own look, so a reopened project is shown,
        // exported and saved the way it was left.
        for key in directorKeys + compositionKeys + Self.visorKeys + Self.liveLookKeys {
            settings[key] = value.settings[key]
        }
        directorSummary = nil
        appliedDirection = liveDirection
        appliedLook = liveLook
        fittedSpan = nil
        vocals = value.vocalPreview && vocals
        manuallySelectedWord = false
        cursor = 0
        updateTrack(value)
        replaceAudio()
        step = reveal
        gpuProof = nil
        proofFallback = nil
        schedulePreview(after: .zero)
    }

    /// Hands the look on screen to the open song before another one replaces
    /// it: an edit may still be waiting for its preview, and Compatibility
    /// rendering never asks for one.
    func commitLook() async throws {
        guard let api, track != nil, var command = trackCommand() else { return }
        command.merge(liveCommand()) { value, _ in value }
        command["automationIntensity"] = .number(intensity)
        let _: StudioSettings = try await api.request("api/studio/look", command)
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
        schedulePreview(after: .zero)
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

    static var visorKeys: [String] { WorkspaceRules.visorKeys }

    func visorDial(_ key: String, fallback: Double) -> Binding<Double> {
        Binding(get: { self.settings["visorControls"]?.fields?[key]?.number ?? fallback },
                set: { self.setVisor(key,.number($0)) })
    }

    func visorFlag(_ key: String, fallback: Bool) -> Binding<Bool> {
        Binding(get: { self.settings["visorControls"]?.fields?[key]?.flag ?? fallback },
                set: { self.setVisor(key,.bool($0)) })
    }

    private func setVisor(_ key: String, _ value: JSONValue) {
        var fields = settings["visorControls"]?.fields ?? [:]
        fields[key] = value
        settings["visorControls"] = .object(fields)
    }

    func regenerateVisor(position: Double? = nil, newSeed: Bool = true) async {
        guard !working else { return }
        if newSeed { settings["visorSeed"] = .number(Double(Int.random(in:1..<2_147_483_647))) }
        _ = position
        guard track != nil else { return }
        await refreshPreview()
    }

    /// The rendered proof clip for installations without a live native
    /// preview (Compatibility renderer, or a Metal device that failed). It is
    /// the existing FFmpeg path and stays a separate, explicit action.
    func renderProofClip() async {
        guard let api, let batchID, var command = trackCommand(), !working else { return }
        pause()
        working = true
        defer { working = false }
        await report {
            command["position"] = .number(cursor)
            command.merge(liveCommand()) { _, value in value }
            command["portableFallback"] = .bool(proofFallback != nil)
            let _: StudioSettings = try await api.request("api/studio/clip", command)
            proof = api.media(batchID, trackIndex, "preview", version: UUID().uuidString).map { AVPlayer(url: $0) }
            sheet = .preview
            proof?.play()
        }
    }

    func render() async {
        guard let api, let batchID, !exportIndices.isEmpty,
              !unresolvedConflicts, !working else { return }
        await settleDirection()
        working = true
        defer { working = false }
        await report {
            let choices = Dictionary(uniqueKeysWithValues: exportIndices.compactMap { index in
                outputChoices[index].map { (String(index), JSONValue.string($0)) }
            })
            var request: StudioSettings = [
                "jobId": .string(batchID), "protectOutputs": .bool(true), "outputs": .object(choices),
                "retryFailed": .bool(retryingExports), "renderer": settings["renderer"] ?? .string("automatic"),
                "outputDir": settings["outputDir"] ?? .null, "again": .bool(exportsAgain)
            ]
            // The look on screen, whether or not its preview has been drawn.
            // Without an open song every song exports as it was prepared.
            if track != nil {
                request["track"] = .number(Double(trackIndex))
                request["automationIntensity"] = .number(intensity)
                request.merge(liveCommand()) { value, _ in value }
            }
            pause()
            let _: JobID = try await api.request("api/studio/render",request)
            retryingExports = false
            outputChoices = [:]
            try await poll()
        }
    }

    func setPresentation(_ mode: String) async {
        guard let api, let batchID, !working else { return }
        working = true
        defer { working = false }
        await report {
            try await commitTiming()
            let route = track?.acousticPilot?.status == "ready" ? "pilot-presentation" : "presentation"
            var value: Track = try await api.request("api/studio/\(route)", [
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
            if let cover, let index, songs.indices.contains(index) { songs[index].choose(.cover, cover) }
            try await poll()
        }
    }

    func closeProof() {
        proof?.pause()
        proof = nil
    }

    func reset(keepSongs: Bool) async {
        guard !working, job?.running != true else { return }
        working = true
        defer { working = false }
        await report {
            if let api, let batchID, job != nil {
                // A queue that the service no longer has must not hold the window.
                let _: StudioSettings? = try? await api.request("api/studio/discard", ["jobId": .string(batchID)])
            }
            pause()
            player.replaceCurrentItem(with: nil)
            previewRequest?.cancel()
            gpuProof = nil
            proofFallback = nil
            previewIssue = nil
            focusPreview = false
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
            step = .files
        }
    }

    func seek(_ time: Double, exact: Bool = false) {
        cursor = min(duration, max(0, time))
        let target = CMTime(seconds: cursor, preferredTimescale: 1000)
        if exact { player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) }
        else { player.seek(to: target) }
    }

    func replaceAudio() {
        guard let batchID, let address = api?.media(batchID, trackIndex, vocals ? "vocals" : "audio") else { return }
        pause()
        let item = AVPlayerItem(url: address)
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
        var safe = WorkspaceRules.withoutAutomation(values)
        if values["automationPreset"] != nil { visualOverride = true }
        safe["extremeMode"] = .bool(false)
        settings.merge(safe) { _, selected in selected }
        if !songs.isEmpty { step = .look }
        sheet = nil
    }

    func trackCommand() -> StudioSettings? {
        batchID.map { ["jobId": .string($0), "track": .number(Double(trackIndex))] }
    }

    private static let catalogueKeys: Set<String> = [
        "formats", "motionDefaults", "motionOptions", "engines", "separators", "facePlacements",
        "faceStyles", "faceExpressions", "faceDials", "facePlacementRatios", "visorProfiles", "directorProfiles", "fonts", "ffmpeg", "ffmpegHint"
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
