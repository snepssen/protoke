import AppKit
import Foundation
import ProtokeCore

/// The workspace's preview lifecycle and live look edits.
///
/// Analysis and appearance are separate: once a song is prepared, every
/// change here is sent with `api/studio/gpu-preview` (presentation keys) or
/// `api/studio/director` (composition and direction keys). Neither route
/// runs recognition, separation or acoustic analysis again; both reuse the
/// prepared song's cached evidence.
extension StudioModel {
    static var liveLookKeys: [String] { WorkspaceRules.liveLookKeys }
    static var directionKeys: [String] { WorkspaceRules.directionKeys }

    /// The values the preview must follow; observed by the workspace.
    var liveLook: StudioSettings {
        settings.filter { Self.liveLookKeys.contains($0.key) || Self.visorKeys.contains($0.key) }
    }

    var liveDirection: StudioSettings {
        settings.filter { Self.directionKeys.contains($0.key) }
    }

    var isPrepared: Bool { track != nil }

    func liveCommand() -> StudioSettings {
        var command: StudioSettings = [:]
        for key in Self.liveLookKeys + Self.visorKeys {
            if let value = settings[key] { command[key] = value }
        }
        command["renderer"] = settings["renderer"]
        command["automationIntensity"] = .number(intensity)
        return command
    }

    /// Debounced, so dragging a slider asks for one recipe when it settles.
    /// Only the wait is cancelled by a newer edit. The request itself runs in
    /// its own task, so an edit never aborts a recipe already in flight; it
    /// queues one follow-up instead.
    func schedulePreview(after delay: Duration = .milliseconds(220)) {
        lookDebounce?.cancel()
        lookDebounce = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            Task { @MainActor [weak self] in await self?.refreshPreview() }
        }
    }

    /// Requests and installs the composition recipe. Overlapping requests
    /// coalesce into one follow-up, so only the latest settings are drawn.
    func refreshPreview() async {
        guard api != nil, track != nil, job?.running != true else { return }
        previewLoading = true
        await previewRequests.run { [weak self] in await self?.requestPreview() }
        previewLoading = previewRequests.running
    }

    private func requestPreview() async {
        guard let api, var command = trackCommand() else { return }
        if settings["renderer"]?.text == "compatibility" {
            gpuProof = nil
            proofFallback = "Compatibility rendering is selected in Render Settings. Render a proof clip to check the FFmpeg output."
            return
        }
        command["position"] = .number(min(max(0, cursor), max(0, duration)))
        if let timing, timing.canSave, let focus = track?.focus {
            command["word"] = .number(Double(focus.index))
            command["revisit"] = .bool(true)
            command["start"] = .number(timing.start)
            command["end"] = .number(timing.end)
        }
        command.merge(liveCommand()) { _, value in value }
        appliedLook = liveLook
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let recipe: NativePreviewRecipe = try await api.request("api/studio/gpu-preview", command)
            let received = ProcessInfo.processInfo.systemUptime
            if recipe.composition == nil {
                gpuProof = nil
                proofFallback = recipe.fallback ?? "This composition cannot be previewed live."
            } else if let gpuProof {
                try gpuProof.replaceComposition(recipe)
            } else if let native = try RenderProof(recipe) {
                gpuProof = native
            }
            if gpuProof != nil { proofFallback = nil }
            previewIssue = nil
            recordRequest(kind: gpuProof == nil ? "fallback" : "recipe", server: received - started,
                          total: ProcessInfo.processInfo.systemUptime - started)
        } catch {
            previewIssue = error.localizedDescription
            if gpuProof == nil {
                proofFallback = "The live preview could not open. \(error.localizedDescription)"
            }
            await recordPreviewFailure()
        }
    }

    func recordRequest(kind: String, server: Double, total: Double) {
        guard let base = ProcessInfo.processInfo.environment["PROTOKE_PREVIEW_METRICS_FILE"] else { return }
        let path = base + ".requests.csv"
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: Data("kind,serviceSeconds,installSeconds,residentMiB\n".utf8))
        }
        let row = String(format: "%@,%.4f,%.4f,%.1f\n", kind, server, total - server, PreviewMetrics.residentMiB())
        if let file = FileHandle(forWritingAtPath: path) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data(row.utf8))
        }
    }

    /// Composition and direction edits reuse `redirect`, which keeps the
    /// saved seed and regenerates only the plan.
    func applyDirectionChange() {
        guard track != nil else { return }
        directionDebounce?.cancel()
        directionDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            while self?.working == true, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard let self, !Task.isCancelled, self.liveDirection != self.appliedDirection else { return }
            await self.redirect(regenerate: false)
        }
    }

    /// A composition or direction chosen a moment ago is planned before the song is saved, exported or left.
    func settleDirection() async {
        guard track != nil else { return }
        while working { try? await Task.sleep(for: .milliseconds(20)) }
        directionDebounce?.cancel()
        if track != nil, liveDirection != appliedDirection { await redirect(regenerate: false) }
    }

    func applyLookChange() {
        guard track != nil, liveLook != appliedLook else { return }
        schedulePreview()
    }

    func toggleFocusPreview() {
        focusPreview.toggle()
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if window.styleMask.contains(.fullScreen) != focusPreview { window.toggleFullScreen(nil) }
    }

    func loadFacePresets() async {
        guard let api, facePresets.isEmpty else { return }
        if let list: FaceCatalogue = try? await api.request("api/face/presets", [:]) { facePresets = list.presets }
    }

    /// The same choice as the Face editor's preset picker: the stored dials
    /// are applied exactly, never symmetrised or merged with defaults.
    func applyFacePreset(_ name: String) {
        guard let preset = facePresets.first(where: { $0.name == name }) else { return }
        WorkspaceRules.applyFacePreset(name: name, dials: preset.dials, to: &settings)
    }

    /// True when the current dials still equal the named preset's dials.
    var faceMatchesPreset: Bool {
        guard let name = settings["faceExpression"]?.text,
              let preset = facePresets.first(where: { $0.name == name }) else { return false }
        guard let dials = settings["faceDials"]?.fields else { return true }
        return dials == preset.dials
    }
}
