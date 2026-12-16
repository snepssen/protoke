import AppKit
import SwiftUI
import ProtokeCore

struct ReviewView: View {
    @Bindable var studio: StudioModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeading(title: "Review & export", subtitle: "Check what each song will render and where it will go.")
                if let job = studio.job {
                    overview(job)
                    if job.running {
                        StudioCard(title: job.cancelRequested == true ? "Stopping" : "Batch progress") {
                            JobProgress(studio: studio)
                        }
                    }
                    if !job.results.isEmpty {
                        StudioCard(title: "Exported videos") {
                            ForEach(job.results, id: \.self) { path in
                                HStack {
                                    Label(filename(path), systemImage: "checkmark.circle.fill").lineLimit(1)
                                    Spacer()
                                    Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                                    Button("Show in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                    }
                                }
                            }
                        }
                    }
                    StudioCard(title: "Queue") {
                        ForEach(job.review.indices, id: \.self) { index in
                            if let item = job.review[index] {
                                summary(item, index: index)
                                if index < job.review.count - 1 { Divider() }
                            }
                        }
                    }
                    if !job.log.isEmpty {
                        StudioCard(title: "") { DisclosureGroup("Render log") { JobProgress(studio: studio) } }
                    }
                } else {
                    Button("Refresh Status") { Task { await studio.report { try await studio.poll() } } }
                }
            }
            .padding(24)
        }
    }

    private func overview(_ job: Job) -> some View {
        let rows = job.review.compactMap { $0 }
        let failedPrep = rows.filter { $0.state == "failedPrepare" }.count
        let failedExport = rows.filter { $0.state == "failedRender" }.count
        let unprepared = rows.filter { $0.state == "queued" }.count
        let skipped = rows.filter { $0.state == "skipped" }.count
        return StudioCard(title: "") {
            HStack {
                Text("Destination").foregroundStyle(.secondary)
                Text(studio.settings["outputDir"]?.text ?? "Beside each audio file")
                    .lineLimit(1).textSelection(.enabled)
                Spacer()
            }
            if !job.running {
                Text("\(studio.exportCount) to export · \(job.results.count) exported · \(failedPrep + failedExport) failed · \(skipped) skipped")
                    .font(.subheadline.monospacedDigit())
                if job.status == "cancelled" {
                    Label("Render stopped. Completed videos were kept.", systemImage: "stop.circle")
                }
                if studio.pending > 0 {
                    HStack {
                        Text("\(studio.pending) \(studio.pending == 1 ? "word uses" : "words use") untimed display. Review is optional.")
                        Spacer()
                        Button("Continue Sync") {
                            if let next = studio.nextPending(after: -1) { Task { await studio.openTrack(next) } }
                        }
                    }
                }
                let unresolved = rows.compactMap { $0.performance?.unresolved }.reduce(0, +)
                if unresolved > 0 {
                    Text("\(unresolved) written placements are uncertain or absent. Export uses the available performance timings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if studio.unresolvedConflicts {
                    Label("Choose how to handle each existing video below.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                HStack {
                    if unprepared > 0 {
                        Button("Resume Preparation") { Task { await studio.retryPreparation() } }
                    } else if failedPrep > 0 {
                        Button("Retry Failed Preparation") { Task { await studio.retryPreparation() } }
                    }
                    if failedExport > 0 {
                        Toggle("Retry failed exports", isOn: $studio.retryingExports)
                    }
                }
                .disabled(studio.working)
            }
        }
    }

    private func summary(_ item: RenderSummary, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.name).font(.headline)
                Spacer()
                Text(stateTitle(item)).font(.caption)
                    .foregroundStyle(item.error == nil ? Color.secondary : Color.orange)
            }
            if let error = item.error {
                Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                if item.state == "failedPrepare", error.localizedCaseInsensitiveContains("artwork"),
                   studio.job?.running != true {
                    Button("Choose Artwork & Retry…") {
                        if let path = FilePicker.choose(FilePicker.images).first {
                            Task { await studio.retryPreparation(index: index, cover: path) }
                        }
                    }
                    .disabled(studio.working)
                }
            }
            if let output = item.output {
                HStack {
                    Text([item.format?.capitalized, item.lyricPalette?.capitalized,
                          item.face == true ? "Face" : (item.waveform == "off" ? nil : "Equaliser")]
                        .compactMap { $0 }.joined(separator: " · "))
                    Spacer()
                    Text(filename(output)).lineLimit(1).help(output)
                }
                .font(.caption).foregroundStyle(.secondary)
                if studio.exportIndices.contains(index), studio.outputExists(output) {
                    Picker("Existing video", selection: Binding(
                        get: { studio.outputChoices[index] ?? "" },
                        set: { studio.outputChoices[index] = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("Choose…").tag("")
                        Text("Keep Both").tag("keep")
                        Text("Replace").tag("replace")
                        Text("Skip").tag("skip")
                    }
                    .font(.caption)
                }
                DisclosureGroup("Details") {
                    VStack(alignment: .leading, spacing: 7) {
                        row("Artwork", item.cover)
                        row("Lyrics", item.lyrics)
                        row("Typeface", [item.font, item.size?.capitalized].compactMap { $0 }.joined(separator: " · "))
                        row("Motion", motion(item))
                        row("Audio", item.vocals == true ? "Isolated vocal available" : "Original mix")
                        row("Timing", "\(item.timed ?? 0) timed · \(item.plain ?? 0) untimed · \(item.remaining ?? 0) pending")
                        if studio.canReviewTiming && studio.job?.running != true {
                            Button("Inspect Timing") { Task { await studio.openTrack(index) } }
                                .disabled(studio.working)
                        }
                    }
                    .padding(.top, 5)
                }
                .font(.caption)
            }
        }
    }

    private func stateTitle(_ item: RenderSummary) -> String {
        if let count = item.remaining, count > 0 { return "\(count) pending" }
        return switch item.state {
        case "queued": "Waiting to process"
        case "preparing": "Processing"
        case "failedPrepare": "Couldn’t prepare"
        case "failedRender": "Export failed"
        case "exporting": "Exporting"
        case "exported": "Exported"
        case "skipped": "Skipped"
        default: "Ready"
        }
    }

    private func row(_ label: String, _ detail: String?) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
            Text(detail?.isEmpty == false ? detail ?? "" : "—").textSelection(.enabled)
        }
    }

    private func motion(_ item: RenderSummary) -> String {
        guard let controls = item.motionControls else { return item.mode?.capitalized ?? "Still" }
        var values: [String] = []
        if controls["frame"]?.flag == true {
            let effect = item.partyEffect ?? "shuffle"
            values.append(studio.effects[effect]?.text ?? effect.capitalized)
        }
        if controls["lights"]?.flag == true { values.append("Edge lighting") }
        if controls["hue"]?.flag == true { values.append("Hue shifts") }
        if item.mode == "extreme" { values.append("Extreme Strobe") }
        return values.isEmpty ? "Still" : values.joined(separator: " · ")
    }
}

struct JobProgress: View {
    let studio: StudioModel

    var body: some View {
        if let job = studio.job {
            if job.running {
                let position = Double(job.itemIndex) + min(1, max(0, job.progress))
                ProgressView(value: position, total: Double(max(1, job.review.count))) {
                    Text("\(stageName(job.stage)) · Song \(job.itemIndex + 1) of \(job.review.count) · \(job.current)")
                }
            }
            if job.preparing == true {
                ForEach(job.review.indices, id: \.self) { index in
                    if let row = job.review[index] {
                        HStack {
                            Text(row.name).lineLimit(1)
                            Spacer()
                            Text(row.state == "ready" ? "Ready" : row.state == "failedPrepare"
                                 ? "Failed" : index == job.itemIndex ? stageName(job.stage) : "Queued")
                        }
                        .font(.caption)
                    }
                }
            }
            if !job.log.isEmpty {
                DisclosureGroup("Processing details") {
                    ScrollView {
                        Text(job.log.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func stageName(_ stage: String) -> String {
        switch stage {
        case "queued", "preparingAudio": "Preparing audio"
        case "separating": "Isolating vocals"
        case "transcribing": "Recognising vocals"
        case "matching": "Matching lyrics"
        case "acoustic": "Listening to the performance"
        case "articulation": "Analysing articulation"
        case "reconstructing": "Reconstructing the performance"
        case "refining": "Refining timing"
        case "karaoke": "Preparing karaoke"
        default: stage.capitalized
        }
    }
}

struct EngineSettings: View {
    @Bindable var studio: StudioModel
    @State private var advanced = false
    @State private var setup: StudioSettings = [:]
    @State private var confirmSetup: String?
    @State private var musicCache: StudioSettings?
    @State private var confirmCache = false

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            PageHeading(title: "Render settings", subtitle: "Manage local transcription and render tools.")
            StudioCard(title: "Video renderer") {
                Picker("Renderer", selection: studio.text("renderer", fallback: "automatic")) {
                    Text("Automatic").tag("automatic")
                    Text("Native GPU").tag("native")
                    Text("Compatibility").tag("compatibility")
                }
                .onChange(of: studio.settings["renderer"]?.text) { _, value in
                    UserDefaults.standard.set(value, forKey: "renderBackend")
                }
                Text("Native GPU supports ambient motion, edge lighting, hue and musical presets. Frame warps and Extreme Strobe use Compatibility.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            StudioCard(title: "Transcription") {
                Picker("Engine", selection: studio.text("engine", fallback: "auto")) {
                    Text("Automatic").tag("auto")
                    ForEach(engines) { engine in
                        Text(engine.label + (engine.available ? "" : " · Unavailable")).tag(engine.name)
                            .disabled(!engine.available && studio.settings["engine"]?.text != engine.name)
                    }
                }
                if let selected = engines.first(where: { $0.name == studio.settings["engine"]?.text }),
                   !selected.reason.isEmpty {
                    Text(selected.reason).foregroundStyle(.secondary)
                }
                if studio.settings["engine"]?.text == "auto" {
                    Text(engines.first(where: \.available).map { "Automatic will use \($0.label)." }
                         ?? "No transcription engine available. Existing transcripts can still be reused.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Reuse existing word-timed transcripts", isOn: studio.flag("reuseJson"))
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    TextField("MacWhisper command", text: studio.text("mwCmd")).padding(.top, 5)
                }
                if !studio.canEditFiles {
                    Text("Engine changes apply to future processing and preparation retries.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            StudioCard(title: "Recognition components") {
                componentRow("speech", title: "Speech recognition",
                             ready: "Words are recognised locally with \(setup["speech"]?.fields?["engine"]?.text ?? "Parakeet").",
                             missing: "Installs the speech recognition runtime and its pinned model once.")
                Divider()
                componentRow("acoustic", title: "Acoustic recognition",
                             ready: "Music-aware word timing, vocal activity and phoneme timing run after every recognition.",
                             missing: "Installs eSpeak NG, the 318 MB phoneme model and the 588 MB music-lyrics model once.")
                Divider()
                componentRow("separation", title: "Vocal separation",
                             ready: "Voices can be separated from the mix with Demucs or MDX-Net.",
                             missing: "Installs the separation runtime (about 1 GB, including PyTorch) and its models once.")
                Text("Downloaded parts are kept and reused offline. Pressing Set Up again only repairs what is missing.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            StudioCard(title: "FFmpeg") {
                Label(studio.ffmpeg ? "Available" : "Setup required",
                      systemImage: studio.ffmpeg ? "checkmark.circle" : "exclamationmark.triangle")
                if !studio.ffmpeg, let hint = studio.defaults["ffmpegHint"]?.text {
                    Text(hint).textSelection(.enabled)
                }
            }
            StudioCard(title: "Musical evidence cache") {
                if let musicCache {
                    Text(musicCache.keys.sorted().map {
                        "\($0.capitalized) \(Int64(musicCache[$0]?.number ?? 0).formatted(.byteCount(style: .file)))"
                    }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                }
                Button("Clear Recomputable Evidence…") { confirmCache = true }
            }
        }
        .padding(24)
        }
            Divider()
            HStack {
                Spacer()
                Button("Done") { studio.sheet = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 520)
        .frame(minHeight: 320, idealHeight: 680, maxHeight: 680)
        .disabled(!studio.canEditFiles && studio.working)
        .task {
            await pollComponents()
            await loadMusicCache(clear: false)
        }
        .confirmationDialog("Clear decoded audio, observations, events and curves?", isPresented: $confirmCache) {
            Button("Clear Evidence", role: .destructive) { Task { await loadMusicCache(clear: true) } }
        }
        .confirmationDialog("Set up this component?", isPresented: Binding(
            get: { confirmSetup != nil }, set: { if !$0 { confirmSetup = nil } }), titleVisibility: .visible) {
            Button("Download and Install") {
                if let name = confirmSetup { Task { await startComponent(name) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmSetup == "speech"
                 ? "Protoke installs its speech recognition runtime and downloads the pinned model from Hugging Face."
                 : confirmSetup == "separation"
                 ? "Protoke installs audio-separator with PyTorch (about 1 GB) and downloads the Demucs and MDX-Net models it does not already have."
                 : "Protoke installs eSpeak NG with your package manager and downloads the pinned 318 MB phoneme model and the 588 MB music-lyrics model (MIT licence) from Hugging Face.")
        }
    }

    @ViewBuilder
    private func componentRow(_ name: String, title: String, ready: String, missing: String) -> some View {
        let state = setup[name]?.fields
        let running = state?["running"]?.flag == true
        HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: state?["ready"]?.flag == true ? "checkmark.circle.fill" : "circle.dashed")
                .font(.headline)
            Spacer()
            if running {
                ProgressView().controlSize(.small)
            } else if state?["ready"]?.flag != true {
                Button("Set Up…") { confirmSetup = name }.disabled(state == nil)
            }
        }
        if let state {
            if running, let line = state["log"]?.array?.last?.text {
                Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let error = state["error"]?.text {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(state["ready"]?.flag == true ? ready : missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if name != "acoustic", state["ready"]?.flag == true, state["restartNeeded"]?.flag == true {
                Text("Restart Protoke to start using it.")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else {
            Text("Checking…").foregroundStyle(.secondary)
        }
    }

    private func startComponent(_ name: String) async {
        guard let api = studio.api else { return }
        await studio.report {
            setup[name] = .object(try await api.request("api/studio/component-setup",
                                                        ["component": .string(name), "confirmed": .bool(true)]))
        }
        await pollComponents()
    }

    private func pollComponents() async {
        guard let api = studio.api else { return }
        repeat {
            await studio.report { setup = try await api.request("api/studio/component-status", [:]) }
            if !setup.values.contains(where: { $0.fields?["running"]?.flag == true }) { break }
            try? await Task.sleep(for: .seconds(1))
        } while !Task.isCancelled
    }

    private func loadMusicCache(clear: Bool) async {
        guard let api = studio.api else { return }
        await studio.report {
            musicCache = try await api.request("api/studio/acoustic-cache", ["clear": .bool(clear)])
        }
    }

    private struct Engine: Decodable, Identifiable {
        let name: String
        let label: String
        let available: Bool
        let reason: String
        var id: String { name }
    }

    private var engines: [Engine] {
        guard let value = studio.defaults["engines"], let data = try? JSONEncoder().encode(value) else { return [] }
        return (try? JSONDecoder().decode([Engine].self, from: data)) ?? []
    }
}

struct StatisticsView: View {
    let studio: StudioModel
    @State private var lookToSave: Statistics.Look?
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(title: "Render stats", subtitle: "See which looks and effects you use and save favourites as presets.")
            ScrollView {
                VStack(spacing: 12) {
                    if let stats = studio.stats {
                        if stats.total == 0 {
                            ContentUnavailableView("No exported videos", systemImage: "chart.bar",
                                                   description: Text("Completed exports will appear here."))
                        } else {
                            StudioCard(title: "Popular looks · \(stats.total) exports") {
                                ForEach(stats.popular) { look in
                                    HStack {
                                        lookDescription(look.settings)
                                        Spacer()
                                        Text("\(look.count)").monospacedDigit().foregroundStyle(.secondary)
                                        Button("Apply") { studio.applyLook(look.settings) }
                                            .disabled(!studio.canEditFiles)
                                        Button("Save Preset") { name = ""; lookToSave = look }
                                    }
                                }
                            }
                        }
                        if !stats.presets.isEmpty {
                            StudioCard(title: "Saved presets") {
                                ForEach(stats.presets) { preset in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(preset.name).fontWeight(.medium)
                                            Text(description(preset.settings)).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Apply") { studio.applyLook(preset.settings) }
                                            .disabled(!studio.canEditFiles)
                                    }
                                }
                            }
                        }
                        if !stats.choices.isEmpty { effectGroup("Selected effects", stats.choices) }
                        if !stats.effects.isEmpty { effectGroup("Effects in exports", stats.effects) }
                    } else { ProgressView() }
                }
            }
            HStack { Spacer(); Button("Done") { studio.sheet = nil }.keyboardShortcut(.defaultAction) }
        }
        .padding(24).frame(width: 580, height: 505)
        .task { await studio.loadStats() }
        .alert("Save Render Preset", isPresented: Binding(get: { lookToSave != nil },
                                                            set: { if !$0 { lookToSave = nil } })) {
            TextField("Preset name", text: $name)
            Button("Cancel", role: .cancel) { lookToSave = nil }
            Button("Save") {
                if let id = lookToSave?.id { Task { await studio.savePreset(name, look: id) } }
                lookToSave = nil
            }
        }
    }

    private func description(_ settings: StudioSettings) -> String {
        let theme = settings["lyricPalette"]?.text?.capitalized
        let format = settings["format"]?.text?.capitalized
        let controls = settings["motionControls"]?.fields
        let effects = studio.effects
        let effect = settings["partyEffect"]?.text
        let motion = controls == nil || controls?["frame"]?.flag == true ? effect.flatMap { effects[$0]?.text } : nil
        return [theme, format, motion].compactMap { $0 }.joined(separator: " · ")
    }

    private func lookDescription(_ settings: StudioSettings) -> some View {
        let controls = settings["motionControls"]?.fields
        let font = settings["font"]?.text
        let size = settings["sizeMode"]?.text?.capitalized
        let waveform = settings["waveform"]?.text.map { $0 == "off" ? "No equaliser" : "Equaliser \($0)" }
        return VStack(alignment: .leading, spacing: 4) {
            Text(description(settings)).fontWeight(.medium)
            Text([font, size, waveform,
                  controls?["lights"]?.flag == true ? "Edge lighting" : nil,
                  controls?["hue"]?.flag == true ? "Hue shifts" : nil]
                 .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                ForEach(["accent", "active", "inactive"], id: \.self) { key in
                    if let colour = settings[key]?.text {
                        Circle().fill(Color(studioHex: colour)).frame(width: 8, height: 8)
                            .accessibilityLabel("\(key) \(colour)")
                    }
                }
                if let strength = controls?["frameStrength"]?.number, controls?["frame"]?.flag == true {
                    let speed = controls?["frameSpeed"]?.number ?? 1
                    Text("\(strength.formatted(.percent.precision(.fractionLength(0)))) · \(speed.formatted())× motion")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let details = differingSettings(settings) {
                Text(details).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3).help(details)
            }
        }
    }

    private func differingSettings(_ settings: StudioSettings) -> String? {
        let peers = studio.stats?.popular.filter { description($0.settings) == description(settings) } ?? []
        guard peers.count > 1 else { return nil }
        let different = Set(peers.flatMap { $0.settings.keys }).sorted().filter { key in
            peers.contains { $0.settings[key] != settings[key] }
        }
        let pairs = different.map { key in
            "\(settingLabel(key)) \(settingValue(settings[key] ?? .null))"
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: " · ")
    }

    private func settingLabel(_ key: String) -> String {
        key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
    }

    private func settingValue(_ value: JSONValue) -> String {
        switch value {
        case .null: "default"
        case .bool(let enabled): enabled ? "on" : "off"
        case .number(let number): number.formatted(.number.precision(.fractionLength(0...2)))
        case .string(let label): label
        case .array(let items): items.map(settingValue).joined(separator: ", ")
        case .object(let values):
            values.keys.sorted().map { "\(settingLabel($0)) \(settingValue(values[$0] ?? .null))" }.joined(separator: ", ")
        }
    }

    private func effectGroup(_ title: String, _ effects: [Statistics.Effect]) -> some View {
        StudioCard(title: title) {
            ForEach(effects) { effect in
                HStack {
                    Text(studio.effects[effect.key]?.text ?? effect.key.replacingOccurrences(of: "-", with: " ").capitalized)
                    Spacer()
                    Text("\(effect.count)").monospacedDigit()
                }
            }
        }
    }
}
