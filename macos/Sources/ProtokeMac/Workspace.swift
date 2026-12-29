import AppKit
import SwiftUI
import ProtokeCore

/// The E28 workspace. One window: the toolbar chooses a workspace and owns
/// the only activity indicator; the centre is always the composition preview
/// and its transport; the right side is the inspector for the workspace.
///
/// Media · Sync · Studio · Export are responsibilities, not pages: the
/// preview, transport and playback position stay put when they change.
struct StudioWindow: View {
    @Bindable var studio: StudioModel
    @AppStorage("appearance") private var appearance = StudioAppearance.dark
    @State private var dropping = false

    var body: some View {
        Group {
            if let error = studio.startupError {
                ContentUnavailableView {
                    Label("Couldn’t open the studio", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error).textSelection(.enabled)
                } actions: {
                    Button("Try Again") { Task { await studio.connect() } }
                }
            } else if studio.api == nil {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("Opening the studio").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if studio.focusPreview {
                VStack(spacing: 0) {
                    PreviewStage(studio: studio)
                    TransportBar(studio: studio).background(.black)
                }
                .background(.black)
                .onExitCommand { studio.toggleFocusPreview() }
            } else {
                workspace
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(StudioStyle.background)
        .navigationTitle(studio.track?.summary.name ?? studio.previewSong?.name ?? "Protoke")
        .navigationSubtitle(studio.step.title)
        .toolbar { toolbar }
        .toolbar(studio.focusPreview ? .hidden : .visible, for: .windowToolbar)
        .preferredColorScheme(appearance.scheme)
        .tint(StudioStyle.accent)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard studio.canEditFiles, !studio.working else { return false }
            Task { @MainActor in
                var paths: [String] = []
                for provider in providers {
                    if let url = try? await provider.loadItem(forTypeIdentifier: "public.file-url") as? Data,
                       let path = URL(dataRepresentation: url, relativeTo: nil)?.path { paths.append(path) }
                }
                await studio.addDropped(paths)
            }
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            if studio.focusPreview { studio.focusPreview = false }
        }
        .sheet(item: $studio.sheet, onDismiss: studio.closeProof) { sheet in
            switch sheet {
            case .settings: EngineSettings(studio: studio)
            case .stats: StatisticsView(studio: studio)
            case .diagnostics: SupportView(studio: studio)
            case .relink: RelinkView(studio: studio)
            case .importing: ImportView(studio: studio)
            case .face: FaceSettings(studio: studio)
            case .preview:
                if let proof = studio.proof {
                    VStack(spacing: 0) {
                        HStack {
                            Label("Proof Clip", systemImage: "film").font(.headline)
                            Spacer()
                            Button("Done") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                        }
                        .padding()
                        if let reason = studio.proofFallback {
                            Text(reason).font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                        }
                        RenderedPreviewPlayer(player: proof).frame(idealWidth: 720, idealHeight: 440)
                    }
                    .frame(minWidth: 560, minHeight: 390)
                }
            }
        }
        .alert("Protoke", isPresented: Binding(get: { studio.alert != nil }, set: {
            if !$0 { studio.alert = nil }
        })) {
            Button("OK") { studio.alert = nil }
        } message: { Text(studio.alert ?? "") }
    }

    private var workspace: some View {
        HSplitView {
            centre
                .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            WorkspaceInspector(studio: studio)
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 460, maxHeight: .infinity)
                .background(StudioStyle.sidebar)
        }
    }

    @ViewBuilder private var centre: some View {
        let stage = VStack(spacing: 0) {
            PreviewStage(studio: studio)
                .frame(minHeight: 200, maxHeight: .infinity)
                .overlay {
                    if dropping {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(StudioStyle.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .padding(6).allowsHitTesting(false)
                    }
                }
            Divider()
            TransportBar(studio: studio)
        }
        switch studio.step {
        case .look:
            stage
        case .files:
            VSplitView {
                stage.frame(minHeight: 260, idealHeight: 420)
                QueueList(studio: studio).frame(minHeight: 90, idealHeight: 150, maxHeight: 320)
            }
        case .sync:
            VSplitView {
                stage.frame(minHeight: 220, idealHeight: 360)
                SyncView(studio: studio, part: .editor).frame(minHeight: 220, idealHeight: 300, maxHeight: 460)
            }
        case .review:
            VSplitView {
                stage.frame(minHeight: 240, idealHeight: 400)
                ReviewView(studio: studio).frame(minHeight: 110, idealHeight: 200, maxHeight: 340)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                Button("Add Song / Stems…") { studio.importFiles() }
                Button("Add Artwork…") { studio.choose(.cover) }.disabled(studio.previewSong == nil || !studio.canEditFiles)
                Button("Add Lyrics…") { studio.choose(.lyrics) }.disabled(studio.previewSong == nil || !studio.canEditFiles)
                Divider()
                Button("Open Project…") {
                    if let path = FilePicker.choose(folders: true).first { Task { await studio.addFolder(path) } }
                }
                Divider()
                Button("Save Portable Project…") { Task { await studio.savePortableProject() } }
                    .disabled(studio.track == nil || studio.job?.running == true)
            } label: {
                Label("Add", systemImage: "plus")
            }
            .help("Add songs, stems, artwork or lyrics, or open a saved Protoke project")
            .disabled(studio.api == nil || studio.working || studio.job?.running == true)
        }
        ToolbarItem(placement: .principal) {
            Picker("Workspace", selection: Binding(get: { studio.step }, set: { studio.changeStep($0) })) {
                ForEach(StudioStep.workspaces, id: \.self) { step in
                    Text(step.title).tag(step)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Media: songs and preparation · Sync: timing · Studio: the look · Export: the video")
            .disabled(studio.api == nil || studio.working || studio.job?.running == true)
        }
        ToolbarItem(placement: .status) {
            ActivityIndicator(studio: studio)
        }
        ToolbarItem(placement: .primaryAction) {
            primaryAction
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Render Settings…") { studio.sheet = .settings }
                Button("Statistics & Presets…") { studio.sheet = .stats }
                Button("Diagnostics…") { studio.sheet = .diagnostics }
                Divider()
                Picker("Appearance", selection: $appearance) {
                    ForEach(StudioAppearance.allCases) { Text($0.label).tag($0) }
                }
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Render settings, statistics, diagnostics and appearance")
            .disabled(studio.api == nil)
        }
    }

    /// One contextual primary action: prepare what is in the queue, then
    /// export it. Sync and Studio editing never need this button.
    @ViewBuilder private var primaryAction: some View {
        if studio.job?.running == true {
            EmptyView()
        } else if studio.batchID == nil {
            Button {
                Task { await studio.prepare() }
            } label: { Label("Prepare", systemImage: "wand.and.sparkles") }
            .help("Recognise lyrics and analyse the songs. Appearance changes afterwards reuse this analysis.")
            .disabled(!studio.canPrepare)
        } else if studio.step != .review {
            Button {
                studio.changeStep(.review)
            } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .help("Review the queue and export videos")
            .disabled(studio.job == nil || studio.working)
        }
    }
}

enum StudioAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
    var scheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}

/// The single authoritative presentation of preparation, export, progress,
/// cancellation and the processing log. Details open in a popover.
struct ActivityIndicator: View {
    @Bindable var studio: StudioModel
    @State private var details = false

    var body: some View {
        HStack(spacing: 8) {
            if let job = studio.job, job.running {
                let position = Double(job.itemIndex) + min(1, max(0, job.progress))
                Button { details.toggle() } label: {
                    HStack(spacing: 7) {
                        ProgressView(value: position, total: Double(max(1, job.review.count)))
                            .progressViewStyle(.circular).controlSize(.small)
                        Text(job.cancelRequested == true ? "Stopping…" : studio.activityText(job))
                            .font(.callout).lineLimit(1).frame(maxWidth: 260, alignment: .leading)
                    }
                }
                .buttonStyle(.plain)
                .help("Show processing details")
                let stopping = studio.requestingStop || job.cancelRequested == true
                Button(role: .destructive) { Task { await studio.stopRender() } } label: {
                    Image(systemName: "stop.fill")
                }
                .help(job.rendering == true ? "Stop export" : "Stop preparation")
                .accessibilityLabel(job.rendering == true ? "Stop export" : "Stop preparation")
                .disabled(stopping)
            } else if studio.working {
                ProgressView().controlSize(.small)
                Text("Working…").font(.callout).foregroundStyle(.secondary)
            } else if let summary = studio.readinessText {
                Button { details.toggle() } label: {
                    Label(summary.text, systemImage: summary.symbol)
                        .font(.callout).foregroundStyle(summary.warning ? Color.orange : Color.secondary)
                        .labelStyle(.titleAndIcon).lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(studio.job == nil)
            }
        }
        .popover(isPresented: $details, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Activity").font(.headline)
                if studio.job != nil { JobProgress(studio: studio) } else { Text("Nothing is running.").foregroundStyle(.secondary) }
            }
            .padding(14).frame(width: 420)
        }
    }
}

extension StudioModel {
    var canPrepare: Bool {
        ffmpeg && !songs.isEmpty && fileIssueCount == 0 && batchID == nil && !working
    }

    var exportTitle: String {
        exportCount == 0 ? "Skip Conflicts" : job?.status == "cancelled"
            ? "Resume \(exportCount) Unfinished"
            : "\(exportsAgain ? "Export Again" : "Export") \(exportCount) \(exportCount == 1 ? "Video" : "Videos")"
    }

    func activityText(_ job: Job) -> String {
        let song = job.review.count > 1 ? " · \(job.itemIndex + 1) of \(job.review.count)" : ""
        return JobProgress.stageName(job.stage) + song
    }

    /// The quiet state shown when nothing runs: what the queue needs next.
    var readinessText: (text: String, symbol: String, warning: Bool)? {
        if !ffmpeg { return ("FFmpeg needed", "exclamationmark.triangle", true) }
        if fileIssueCount > 0 { return ("\(fileIssueCount) file \(fileIssueCount == 1 ? "issue" : "issues")", "exclamationmark.triangle", true) }
        guard let job else { return songs.isEmpty ? nil : ("Not prepared", "circle.dashed", false) }
        switch job.status {
        case "review" where pending > 0: return ("\(pending) \(pending == 1 ? "word" : "words") to review", "text.badge.checkmark", false)
        case "review": return ("Prepared", "checkmark.circle", false)
        case "done": return ("Exported", "checkmark.circle.fill", false)
        case "cancelled", "prepareCancelled": return ("Stopped", "pause.circle", true)
        case "failed", "partial": return ("Finished with problems", "exclamationmark.triangle", true)
        default: return (job.status.capitalized, "circle", false)
        }
    }
}

/// The inspector for the current workspace.
struct WorkspaceInspector: View {
    @Bindable var studio: StudioModel

    var body: some View {
        switch studio.step {
        case .files: MediaInspector(studio: studio)
        case .sync: SyncView(studio: studio, part: .inspector)
        case .look: StudioInspector(studio: studio)
        case .review: ExportInspector(studio: studio)
        }
    }
}
