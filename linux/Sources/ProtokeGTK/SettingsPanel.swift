import CGtk
import Foundation
import ProtokeCore

extension LinuxStudio {
    func showSettings() {
        if let api { SettingsPanel(studio: self, api: api).present() }
    }
}

/// Recognition, the downloaded models, what ran, and the evidence cache.
final class SettingsPanel {
    private let studio: LinuxStudio
    private let api: StudioClient
    private let window: Widget
    private let body = vertical(8)
    private let issue = note("", warning: true)
    private var components: StudioSettings = [:]
    private var stages: StudioSettings = [:]
    private var work: StudioSettings = [:]
    private var cache: StudioSettings = [:]
    private var following = false
    private var isOpen = true

    init(studio: LinuxStudio, api: StudioClient) {
        (self.studio, self.api) = (studio, api)
        window = panelWindow(studio.window, title: "Render Settings", width: 560, height: 680)
    }

    func present() {
        let layout = vertical()
        margin(layout, 16)
        let window = window
        let done = button("Done", primary: true) { gtk_window_close(gtkTyped(window)) }
        gtk_widget_set_halign(done, GTK_ALIGN_END)
        append(layout, scrollPanel(body), issue, done)
        gtk_window_set_child(gtkTyped(window), layout)
        onSignal(window, "destroy") { [weak self] in
            self?.isOpen = false
            onGTK { self?.studio.refresh() }
        }
        rebuild()
        presentPanel(window, ownedBy: self)
        load()
        follow()
    }

    private func load() {
        let api = api
        studio.quietly({
            let stages: StudioSettings = try await api.request("api/analysis-capabilities")
            let work: StudioSettings = try await api.request("api/implementations")
            let cache: StudioSettings = try await api.request("api/studio/acoustic-cache", ["clear": .bool(false)])
            let defaults: StudioSettings = try await api.request("api/defaults")
            return (stages, work, cache, defaults)
        }) { [weak self] result in
            guard let self, isOpen else { return }
            switch result {
            case .success(let found):
                (stages, work, cache) = (found.0, found.1, found.2)
                for key in ["engines", "separators"] { studio.defaults[key] = found.3[key] }
                rebuild()
            case .failure(let error): show(error)
            }
        }
    }

    private func show(_ error: Error) { gtk_label_set_text(gtkOpaque(issue), error.localizedDescription) }

    /// Asks for the components, and again while one of them is at work.
    private func follow() {
        guard !following else { return }
        following = true
        let api = api
        studio.quietly({ try await api.request("api/studio/component-status", [:], as: StudioSettings.self) }) { [weak self] result in
            guard let self, isOpen else { return }
            following = false
            switch result {
            case .success(let state):
                let wasRunning = isWorking
                components = state
                rebuild()
                if isWorking { studio.later(1000) { [weak self] in if self?.isOpen == true { self?.follow() } } } else if wasRunning { load() }
            case .failure(let error): show(error)
            }
        }
    }

    private var isWorking: Bool { components.values.contains { $0.fields?["running"]?.flag == true } }

    private func change(_ name: String, _ action: String) {
        let api = api
        gtk_label_set_text(gtkOpaque(issue), "")
        studio.quietly({
            try await api.request("api/studio/\(action)", ["component": .string(name), "confirmed": .bool(true)], as: StudioSettings.self)
        }) { [weak self] result in
            guard let self, isOpen else { return }
            switch result {
            case .success(let state):
                components[name] = .object(state)
                rebuild()
                follow()
                if action == "component-remove" { load() }
            case .failure(let error): show(error)
            }
        }
    }

    private func rebuild() {
        clearBox(body)
        let engines = studio.defaults["engines"]?.array?.compactMap(\.fields) ?? []
        let chosen = studio.settings["engine"]?.text ?? "auto"
        var choices: [(key: String, title: String)] = [("auto", "Automatic")]
        for engine in engines {
            guard let key = engine["name"]?.text else { continue }
            choices.append((key, (engine["label"]?.text ?? key) + (engine["available"]?.flag == true ? "" : " · Unavailable")))
        }
        if !choices.contains(where: { $0.key == chosen }) { choices.append((chosen, "\(chosen) · Unavailable")) }
        let selected = engines.first { chosen == "auto" ? $0["available"]?.flag == true : $0["name"]?.text == chosen }
        let explanation = chosen != "auto" ? selected?["reason"]?.text ?? "" : selected?["label"]?.text.map { "Automatic will use \($0)." }
            ?? "No recogniser is set up. Existing transcripts can still be reused."
        append(body, section("Transcription", [
            field("Engine", menu(choices, selected: chosen) { [weak self] engine in
                self?.studio.settings["engine"] = .string(engine)
                onGTK { self?.rebuild() }
            }),
            toggle("Reuse existing word-timed transcripts", studio.settings["reuseJson"]?.flag == true) { [weak self] in self?.studio.settings["reuseJson"] = .bool($0) },
        ], footer: explanation.isEmpty ? nil : explanation))

        var rows = [
            component("speech", "Speech recognition", ready: "Words are recognised locally with \(components["speech"]?.fields?["engine"]?.text ?? "Parakeet").",
                      missing: "Downloads the pinned 2.5 GB speech model once.",
                      ask: "Protoke downloads the pinned 2.5 GB Parakeet model (CC BY 4.0) from Hugging Face."),
        ]
        if components["speechBackup"] != nil {
            rows.append(component("speechBackup", "Second speech recogniser", ready: "Takes over when the first recogniser fails.",
                                  missing: "Optional. Downloads another pinned 2.5 GB model.",
                                  ask: "Protoke downloads the pinned 2.5 GB Parakeet model for ONNX Runtime (CC BY 4.0) from Hugging Face."))
        }
        rows += [
            component("acoustic", "Acoustic recognition",
                      ready: "Music-aware word timing and vocal activity run after every recognition. Some words also get the sounds inside them.",
                      missing: "Downloads the 588 MB music-lyrics model and the 318 MB phoneme model once. Sounds inside words also need eSpeak NG from your distribution.",
                      ask: "Protoke downloads the pinned 318 MB phoneme model and the 588 MB music-lyrics model (MIT licence) from Hugging Face."),
            component("separation", "Vocal separation", ready: "Voices are separated from the mix with MDX-Net.",
                      missing: "Optional. Downloads the pinned 67 MB MDX-Net model once. Without it, supplied stems or the full mix are used.",
                      ask: "Protoke downloads the pinned 67 MB MDX-Net model of Ultimate Vocal Remover from GitHub. Its developers let other apps use their models with credit, but state no licence for this one."),
        ]
        append(body, section("Recognition components", rows, footer: "Downloaded parts are kept and reused offline. A download that stops continues where it was."))

        let analysis = [("music", "Music-aware timing"), ("phonemes", "Sounds inside words")].compactMap { key, title in
            stages[key]?.text.map { AnalysisStage(stage: key, title: title, status: $0) }
        }
        if !analysis.isEmpty {
            append(body, section("Analysis stages", analysis.map { note("\($0.title) · \($0.statusText)", warning: $0.status != "ready") }))
        }
        let parts = work["parts"]?.fields ?? [:]
        if !parts.isEmpty {
            append(body, section("How this session ran", parts.keys.sorted().map { part in
                note("\(part) · " + (parts[part]?.fields ?? [:]).keys.sorted().map(\.capitalized).joined(separator: ", "))
            }))
        }
        append(body, section("FFmpeg", [note(studio.ffmpeg ? "Available" : studio.defaults["ffmpegHint"]?.text ?? "Setup required", warning: !studio.ffmpeg)]))
        append(body, section("Musical evidence cache", [
            note(cache.keys.sorted().map { "\($0.capitalized) \(size(cache[$0]))" }.joined(separator: " · ")),
            button("Clear Recomputable Evidence…") { [weak self] in
                guard let self else { return }
                showDialog(window, title: "Clear Evidence?", text: "Clear decoded audio, observations, events and curves? Protoke makes them again when a song needs them.",
                           actions: ["Clear Evidence"]) { [weak self] _ in self?.clearCache() }
            },
        ]))
    }

    private func clearCache() {
        let api = api
        studio.quietly({ try await api.request("api/studio/acoustic-cache", ["clear": .bool(true)], as: StudioSettings.self) }) { [weak self] result in
            guard let self, isOpen else { return }
            switch result {
            case .success(let left):
                cache = left
                rebuild()
            case .failure(let error): show(error)
            }
        }
    }

    private func size(_ value: JSONValue?) -> String {
        let bytes = value?.number ?? 0
        return bytes >= 1e9 ? String(format: "%.1f GB", bytes / 1e9) : bytes >= 1e6 ? "\(Int(bytes / 1e6)) MB" : "\(Int(bytes / 1000)) kB"
    }

    private func component(_ key: String, _ title: String, ready: String, missing: String, ask: String) -> Widget {
        let group = vertical(4), row = horizontal()
        let label = textLabel(title)
        gtk_widget_set_hexpand(label, 1)
        append(row, label)
        append(group, row)
        guard let state = components[key]?.fields else {
            append(group, note("Checking…"))
            return group
        }
        let isReady = state["ready"]?.flag == true, removable = state["removable"]?.number ?? 0
        if state["running"]?.flag == true {
            if state["progress"]?.number != nil { append(row, button("Stop") { [weak self] in self?.change(key, "component-stop") }) }
        } else {
            if isReady || removable > 0 {
                append(row, button("Check Files") { [weak self] in self?.change(key, "component-check") })
                if removable > 0 {
                    append(row, button("Remove…") { [weak self] in
                        guard let self else { return }
                        showDialog(window, title: "Remove the Downloaded Files?", text: "This frees \(size(state["removable"])). Prepared songs keep their timing. "
                            + "Set Up downloads the files again.", actions: ["Remove"]) { [weak self] _ in self?.change(key, "component-remove") }
                    })
                }
            }
            if !isReady, !(key == "acoustic" && state["musicRuntime"]?.flag == false) {
                append(row, button("Set Up…", primary: true) { [weak self] in
                    guard let self else { return }
                    showDialog(window, title: "Set Up \(title)?", text: ask, actions: ["Download and Install"]) { [weak self] _ in self?.change(key, "component-setup") }
                })
            }
        }
        if state["running"]?.flag == true {
            let bar = gtk_progress_bar_new()!
            if let fraction = state["progress"]?.number { gtk_progress_bar_set_fraction(gtkOpaque(bar), fraction) }
            append(group, bar, note(state["message"]?.text ?? state["log"]?.array?.last?.text ?? "Working"))
        } else if key == "acoustic", state["musicRuntime"]?.flag == false {
            append(group, note("Acoustic inference is not part of this build. Lyrics use the speech recogniser.", warning: true))
        } else if let error = state["error"]?.text {
            append(group, note(error, warning: true))
        } else {
            append(group, note(isReady ? ready : missing))
            if let partial = state["partial"]?.number, partial > 0 { append(group, note("\(size(state["partial"])) of an unfinished download is kept.")) }
            if let extra = state["note"]?.text { append(group, note(extra)) }
        }
        return group
    }
}
