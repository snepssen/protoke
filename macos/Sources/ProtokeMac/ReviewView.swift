import AppKit
import SwiftUI
import ProtokeCore

struct ReviewView: View {
    @Bindable var studio: StudioModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let job = studio.job {
                    overview(job)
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
                } else if studio.batchID != nil {
                    Button("Refresh Status") { Task { await studio.report { try await studio.poll() } } }
                } else {
                    Text("Prepare the queue in Media before exporting.").foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
        .background(StudioStyle.background)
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
                    Text(filename(output)).lineLimit(1).help(studio.outputPath(index) ?? output)
                }
                .font(.caption).foregroundStyle(.secondary)
                if studio.exportIndices.contains(index), let target = studio.outputPath(index), studio.outputExists(target) {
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
                    Text("\(Self.stageName(job.stage)) · Song \(job.itemIndex + 1) of \(job.review.count) · \(job.current)")
                }
            }
            if job.preparing == true {
                ForEach(job.review.indices, id: \.self) { index in
                    if let row = job.review[index] {
                        HStack {
                            Text(row.name).lineLimit(1)
                            Spacer()
                            Text(row.state == "ready" ? "Ready" : row.state == "failedPrepare"
                                 ? "Failed" : index == job.itemIndex ? Self.stageName(job.stage) : "Queued")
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

    static func stageName(_ stage: String) -> String {
        switch stage {
        case "queued", "preparingAudio": "Preparing audio"
        case "separating": "Isolating vocals"
        case "transcribing": "Recognising vocals"
        case "matching": "Matching lyrics"
        case "acoustic": "Listening to the performance"
        case "acousticPilot": "Running the native acoustic pilot"
        case "wordSounds": "Timing sounds inside words"
        case "direction": "Planning visual direction"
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
    private var hasESpeak: Bool { setup["acoustic"]?.fields?["espeak"]?.text != nil }
    @State private var confirmSetup: String?
    @State private var confirmRemoval: String?
    @State private var musicCache: StudioSettings?
    @State private var work: StudioSettings?
    @State private var analysis: [AnalysisStage] = []
    @State private var confirmCache = false

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            PageHeading(title: "Render settings", subtitle: "Local recognition components, FFmpeg and caches. The video renderer is chosen in Export.")
            StudioCard(title: "Transcription") {
                Picker("Engine", selection: studio.text("engine", fallback: "auto")) {
                    Text("Automatic").tag("auto")
                    ForEach(engines) { engine in
                        Text(engine.label + (engine.available ? "" : " · Unavailable")).tag(engine.name)
                            .disabled(!engine.available && studio.settings["engine"]?.text != engine.name)
                    }
                    if let missingEngine { Text("\(missingEngine) · Unavailable").tag(missingEngine) }
                }
                if missingEngine != nil {
                    Text("The recogniser these settings ask for is not part of Protoke. Words it recognised before are still used. Choose Automatic to recognise new songs.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                             missing: setup["speech"]?.fields?["runtime"]?.flag == true
                             ? "Downloads the pinned 2.5 GB speech model once."
                             : "Installs the speech recognition runtime and its pinned model once.")
                if setup["speechBackup"] != nil {
                    Divider()
                    componentRow("speechBackup", title: "Second speech recogniser",
                                 ready: "Parakeet (ONNX) takes over when the first recogniser fails.",
                                 missing: "Optional. Downloads another pinned 2.5 GB model that takes over when the first recogniser fails.")
                }
                Divider()
                componentRow("acoustic", title: "Acoustic recognition",
                             ready: "Music-aware word timing and vocal activity run after every recognition. Some words also get the sounds inside them.",
                             missing: "\(hasESpeak ? "Downloads" : "Installs eSpeak NG,") the 318 MB phoneme model and the 588 MB music-lyrics model once.")
                Divider()
                componentRow("separation", title: "Vocal separation",
                             ready: setup["separation"]?.fields?["demucs"]?.flag == true ? "Voices are separated from the mix with MDX-Net, or with Demucs when Fast is chosen." : "Voices are separated from the mix with MDX-Net when no stem is supplied.",
                             missing: "Optional. Downloads the pinned 67 MB MDX-Net model once. Without it, supplied stems or the full mix are used.")
                if let timing = setup["soundTiming"]?.fields {
                    Divider()
                    componentRow("soundTiming", title: "Sound timing (experimental)",
                                 ready: "Can highlight syllables and sounds inside words. Turn it on in Media.",
                                 missing: timing["model"]?.flag == true ? timing["needs"]?.text ?? "" : "Optional. Downloads a 0.9 MB model once. It also needs Acoustic recognition.")
                }
                if !analysis.isEmpty {
                    Divider()
                    ForEach(analysis) { stage in
                        LabeledContent(stage.title) {
                            Text(stage.statusText).foregroundStyle(["ready", "not-included"].contains(stage.status) ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        }
                        .font(.callout)
                    }
                }
                Text("Downloaded parts are kept and reused offline. A download that stops continues where it was.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let work, work["nativeOnly"]?.flag != true || work["parts"]?.fields?.isEmpty == false {
                StudioCard(title: "How this session ran") {
                    if work["nativeOnly"]?.flag != true {
                        Text(work["serviceRunning"]?.flag == true ? "The Python service named in PROTOKE_BACKEND is running."
                             : work["serviceStopped"]?.flag == true ? "The Python service stopped by itself. What it did before that is not listed here."
                             : "A Python service is named in PROTOKE_BACKEND. It has not been needed yet.").foregroundStyle(.secondary)
                    }
                    let parts = work["parts"]?.fields ?? [:]
                    ForEach(parts.keys.sorted(), id: \.self) { part in
                        LabeledContent(part) { Text(Self.implementers(parts[part]?.fields ?? [:])).foregroundStyle(.secondary) }.font(.callout)
                    }
                }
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
            await loadAnalysis()
            await studio.report { work = try await studio.api?.request("api/implementations") }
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
                 ? (setup["speech"]?.fields?["runtime"]?.flag == true
                    ? "Protoke downloads the pinned 2.5 GB Parakeet model (CC BY 4.0) from Hugging Face."
                    : "Protoke installs its speech recognition runtime and downloads the pinned model from Hugging Face.")
                 : confirmSetup == "speechBackup"
                 ? "Protoke downloads the pinned 2.5 GB Parakeet model for ONNX Runtime (CC BY 4.0) from Hugging Face."
                 : confirmSetup == "soundTiming"
                 ? "Protoke downloads its own 0.9 MB sound timing model. It is experimental, and the credits for its training recordings come with it."
                 : confirmSetup == "separation"
                 ? "Protoke downloads the pinned 67 MB MDX-Net model of Ultimate Vocal Remover from GitHub. Its developers let other apps use their models with credit, but state no licence for this one."
                 : "Protoke \(hasESpeak ? "" : "installs eSpeak NG with your package manager and ")downloads the pinned 318 MB phoneme model and the 588 MB music-lyrics model (MIT licence) from Hugging Face.")
        }
        .confirmationDialog("Remove the downloaded files?", isPresented: Binding(
            get: { confirmRemoval != nil }, set: { if !$0 { confirmRemoval = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let name = confirmRemoval { Task { await change(name, "component-remove", confirmed: true) } }
            }
        } message: {
            Text("This frees \(removable(confirmRemoval).formatted(.byteCount(style: .file))). Prepared songs keep their timing. Set Up downloads the files again.")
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
                if state?["progress"]?.number != nil {
                    Button("Stop") { Task { await change(name, "component-stop") } }
                } else {
                    ProgressView().controlSize(.small)
                }
            } else {
                // Also for a stopped download or a component that lacks something else.
                if state?["canCheck"]?.flag == true, state?["ready"]?.flag == true || removable(name) > 0 {
                    Menu("Manage") {
                        Button("Check Files") { Task { await change(name, "component-check") } }
                        Button("Remove Downloaded Files…") { confirmRemoval = name }.disabled(removable(name) == 0)
                    }
                    .fixedSize()
                }
                if state?["ready"]?.flag != true && !(name == "acoustic" && state?["musicRuntime"]?.flag == false) && !(name == "soundTiming" && state?["model"]?.flag == true) {
                    Button("Set Up…") { confirmSetup = name }.disabled(state == nil)
                }
            }
        }
        if let state {
            if running, let fraction = state["progress"]?.number {
                ProgressView(value: fraction)
                Text(state["message"]?.text ?? "Downloading").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else if running, let line = state["log"]?.array?.last?.text {
                Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if name == "acoustic", state["musicRuntime"]?.flag == false {
                Text("Native acoustic inference is unavailable in this build. Lyrics use the selected speech recogniser.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error = state["error"]?.text {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(state["ready"]?.flag == true ? ready : missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let partial = state["partial"]?.number, partial > 0 {
                    Text("\(Int64(partial).formatted(.byteCount(style: .file))) of an unfinished download is kept.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let note = state["note"]?.text {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if name != "acoustic", state["ready"]?.flag == true, state["restartNeeded"]?.flag == true {
                Text("Restart Protoke to start using it.")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else {
            Text("Checking…").foregroundStyle(.secondary)
        }
    }

    private func startComponent(_ name: String) async { await change(name, "component-setup", confirmed: true) }

    private func change(_ name: String, _ action: String, confirmed: Bool = false) async {
        guard let api = studio.api else { return }
        await studio.report {
            setup[name] = .object(try await api.request("api/studio/\(action)",
                                                        ["component": .string(name), "confirmed": .bool(confirmed)]))
        }
        // Stopping is seen by the loop that already follows the download.
        if action != "component-stop" {
            await pollComponents()
            await loadAnalysis()
            await studio.refreshEngines()
        }
    }

    /// Bytes of this component that belong to Protoke alone.
    private func removable(_ name: String?) -> Int64 {
        Int64(name.flatMap { setup[$0]?.fields?["removable"]?.number } ?? 0)
    }

    private func pollComponents() async {
        guard let api = studio.api else { return }
        repeat {
            await studio.report { setup = try await api.request("api/studio/component-status", [:]) }
            if !setup.values.contains(where: { $0.fields?["running"]?.flag == true }) { break }
            try? await Task.sleep(for: .seconds(1))
        } while !Task.isCancelled
    }

    /// "Native", or every implementation with its count when it was not only that.
    private static func implementers(_ counts: StudioSettings) -> String {
        let names = ["native": "Native", "python": "Python", "ffmpeg": "FFmpeg", "macwhisper": "MacWhisper"]
        let used = counts.keys.sorted { (counts[$0]?.number ?? 0, $1) > (counts[$1]?.number ?? 0, $0) }
        return used.count == 1 ? names[used[0]] ?? used[0]
            : used.map { "\(names[$0] ?? $0) \(Int(counts[$0]?.number ?? 0))" }.joined(separator: " · ")
    }

    /// What each analysis stage can do on this computer now.
    private func loadAnalysis() async {
        guard let api = studio.api else { return }
        await studio.report {
            let found: StudioSettings = try await api.request("api/analysis-capabilities")
            analysis = [("music", "Music-aware timing"), ("phonemes", "Sounds inside words"), ("pilot", "Acoustic pilot"), ("sounds", "Experimental sound timing")].compactMap { key, title in
                guard let status = found[key]?.text else { return nil }
                // Releases leave the pilot out, and its models cannot be downloaded: nothing to set up, so nothing to show.
                if key == "pilot", ["model-absent", "runtime-absent"].contains(status) { return nil }
                return AnalysisStage(stage: key, title: title, status: status)
            }
        }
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

    /// A recogniser chosen before, that this build does not have.
    private var missingEngine: String? {
        guard let name = studio.settings["engine"]?.text, name != "auto", !name.isEmpty, !engines.contains(where: { $0.name == name }) else { return nil }
        return name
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
