import AppKit
import SwiftUI
import ProtokeCore
import AVKit

@main
struct ProtokeApp: App {
    @NSApplicationDelegateAdaptor(StudioDelegate.self) private var delegate
    @State private var studio = StudioModel()

    var body: some Scene {
        WindowGroup {
            StudioWindow(studio: studio)
                .task { await studio.connect() }
                .onAppear { delegate.studio = studio }
        }
        .defaultSize(width: 1100, height: 790)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .help) {
                Button("Diagnostics…") { studio.sheet = .diagnostics }.disabled(studio.api == nil)
            }
            CommandGroup(after: .saveItem) {
                Button("Save Portable Project…") { Task { await studio.savePortableProject() } }
                    .disabled(studio.track == nil || studio.job?.running == true)
            }
            CommandGroup(after: .appSettings) {
                Button("Render Settings…") { studio.sheet = .settings }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(studio.api == nil)
            }
        }
    }
}

final class StudioDelegate: NSObject, NSApplicationDelegate {
    var studio: StudioModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard studio?.job?.running == true || studio?.working == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Protoke is still working"
        alert.informativeText = "Quitting stops the current operation."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit Protoke")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { studio?.service.stop() }
}

struct StudioWindow: View {
    @Bindable var studio: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if let error = studio.startupError {
                    ContentUnavailableView {
                        Label("Couldn’t open the render service", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error).textSelection(.enabled)
                    } actions: {
                        Button("Try Again") { Task { await studio.connect() } }
                    }
                } else if studio.api == nil {
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.small)
                        Text("Starting the render service").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        sidebar.frame(width: 188)
                        Divider()
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 820, minHeight: 640)
        .background(StudioStyle.background)
        .preferredColorScheme(.dark)
        .tint(StudioStyle.accent)
        .sheet(item: $studio.sheet, onDismiss: studio.closeProof) { sheet in
            switch sheet {
            case .settings: EngineSettings(studio: studio)
            case .stats: StatisticsView(studio: studio)
            case .diagnostics: SupportView(studio: studio)
            case .face: FaceSettings(studio: studio)
            case .preview:
                if let native = studio.gpuProof {
                    VStack(spacing: 12) {
                        HStack {
                            Label("Composition Preview", systemImage: "play.rectangle").font(.headline)
                            Spacer()
                            Button("Done") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                        }
                        NativeRenderPreview(studio: studio, proof: native).id(ObjectIdentifier(native))
                    }
                    .padding()
                    .frame(minWidth: 560, idealWidth: 760, minHeight: 390, idealHeight: 500)
                } else if let proof = studio.proof {
                    VStack(spacing: 0) {
                        HStack {
                            Label("Render Preview", systemImage: "play.rectangle").font(.headline)
                            Spacer()
                            Button("Done") { studio.sheet = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                        .padding()
                        if let reason = studio.proofFallback {
                            Text(reason).font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                        }
                        RenderedPreviewPlayer(player: proof)
                            .frame(idealWidth: 720, idealHeight: 440)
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

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "waveform.path")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(StudioStyle.accent)
                .frame(width: 40, height: 40)
                .background(StudioStyle.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            Text("Protoke").font(.system(size: 22, weight: .semibold))
            Spacer()
            Button { studio.sheet = .stats } label: { Label("Stats", systemImage: "chart.bar.xaxis") }
                .help("Render statistics and presets")
            Button { studio.sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
                .help("Transcription engine and FFmpeg")
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 22)
        .frame(height: 66)
        .disabled(studio.api == nil)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(StudioStep.allCases, id: \.self) { step in
                Button { studio.changeStep(step) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: step.symbol).frame(width: 19)
                        Text(step.title)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13, weight: studio.step == step ? .semibold : .regular))
                    .foregroundStyle(studio.step == step ? StudioStyle.accent : .secondary)
                    .padding(.horizontal, 11)
                    .frame(height: 39)
                    .background(studio.step == step ? StudioStyle.accent.opacity(0.10) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled(step))
                .accessibilityAddTraits(studio.step == step ? .isSelected : [])
            }
            Spacer()
            if !studio.songs.isEmpty {
                Label("\(studio.songs.count) \(studio.songs.count == 1 ? "song" : "songs")", systemImage: "music.note")
                    .font(.callout).foregroundStyle(.secondary).padding(.leading, 9)
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity)
        .background(StudioStyle.sidebar)
    }

    private func disabled(_ step: StudioStep) -> Bool {
        if studio.working || studio.job?.running == true { return true }
        return switch step {
        case .files: false
        case .look: studio.songs.isEmpty
        case .sync: !studio.canReviewTiming || studio.track == nil
        case .review: studio.job == nil
        }
    }

    @ViewBuilder private var content: some View {
        switch studio.step {
        case .files: FilesView(studio: studio)
        case .look: LookView(studio: studio)
        case .sync: SyncView(studio: studio)
        case .review: ReviewView(studio: studio)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            ForEach(StudioStep.allCases, id: \.self) { step in
                HStack(spacing: 5) {
                    if step.rawValue < studio.step.rawValue && (step != .sync || studio.pending == 0) {
                        Image(systemName: "checkmark.circle.fill")
                    } else {
                        Image(systemName: step == studio.step ? "circle.inset.filled" : "circle")
                    }
                    Text(step == .review ? "Export" : step.title).lineLimit(1)
                }
                .font(.caption.weight(step == studio.step ? .semibold : .regular))
                .foregroundStyle(step == studio.step ? StudioStyle.accent : .secondary)
                .accessibilityLabel(step == studio.step ? "\(step.title), current step" : step.title)
            }
            Spacer()
            if studio.api != nil { footerActions }
        }
        .padding(.horizontal, 22)
        .frame(height: 58)
    }

    @ViewBuilder private var footerActions: some View {
        if studio.job?.running == true {
            ProgressView().controlSize(.small)
            let stopping = studio.requestingStop || studio.job?.cancelRequested == true
            let rendering = studio.job?.rendering == true
            Button(stopping ? "Stopping…" : (rendering ? "Stop Render" : "Stop Processing"), role: .destructive) {
                Task { await studio.stopRender() }
            }
            .disabled(stopping)
        } else if studio.working || studio.job?.running == true {
            ProgressView().controlSize(.small)
        } else {
            switch studio.step {
            case .files:
                Button("Continue to Look") { studio.changeStep(.look) }
                    .disabled(studio.songs.isEmpty)
                Button("Recognise Lyrics") { Task { await studio.prepare() } }
                    .buttonStyle(.borderedProminent).disabled(studio.songs.isEmpty)
                    .disabled(!studio.canEditFiles || !studio.ffmpeg || studio.fileIssueCount > 0)
            case .look:
                if studio.canEditFiles {
                    if studio.settings["automationPreset"]?.text != "off" {
                        Button("Prepare Without Lyrics") { Task { await studio.prepare(recognise: false) } }
                            .disabled(!studio.ffmpeg || studio.songs.isEmpty || studio.fileIssueCount > 0)
                    }
                    Button("Recognise Lyrics") { Task { await studio.prepare() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!studio.ffmpeg || studio.songs.isEmpty || studio.fileIssueCount > 0)
                } else {
                    Button("Edit Look…") { Task { await studio.reset(keepSongs: true) } }
                }
            case .sync:
                if studio.canReviewTiming, studio.track != nil {
                    syncActions
                } else if studio.batchID != nil && studio.job == nil {
                    Button("Refresh Status") { Task { await studio.report { try await studio.poll() } } }
                }
            case .review:
                if !studio.exportIndices.isEmpty {
                    let title = studio.exportCount == 0 ? "Skip Conflicts" : studio.job?.status == "cancelled"
                        ? "Resume \(studio.exportCount) Unfinished"
                        : "Export \(studio.exportCount) \(studio.exportCount == 1 ? "Video" : "Videos")"
                    Button(title) { Task { await studio.render() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(studio.unresolvedConflicts)
                } else {
                    Button("New Queue") { Task { await studio.reset(keepSongs: false) } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
    @ViewBuilder private var syncActions: some View {
        if let track = studio.track, let focus = track.focus {
            if let previous = studio.previousWordIndex {
                Button("Previous Word") { Task { await studio.selectWord(previous) } }
                    .keyboardShortcut(.leftArrow, modifiers: [.option])
            }
            if let pending = track.pendingWord, pending != focus.index {
                Button("Next Unreviewed") { Task { await studio.selectWord(pending) } }
            }
            Button("Leave Untimed") { Task { await studio.saveWord(untimed: true) } }
            Button(focus.index == track.pendingWord ? "Save & Next" : "Save Timing") {
                Task { await studio.saveWord(untimed: false) }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.rightArrow, modifiers: [.option])
            .disabled(studio.timing?.canSave != true)
        } else if let next = studio.nextPending(after: studio.trackIndex) {
            Button("Next Song") { Task { await studio.openTrack(next) } }
                .buttonStyle(.borderedProminent)
        } else {
            if let previous = studio.previousWordIndex {
                Button("Previous Word") { Task { await studio.selectWord(previous) } }
            }
            Button("Review Queue") { studio.changeStep(.review) }.buttonStyle(.borderedProminent)
        }
    }

}

private struct RenderedPreviewPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

enum StudioStyle {
    static let background = Color(red: 0.083, green: 0.092, blue: 0.116)
    static let sidebar = Color(red: 0.067, green: 0.075, blue: 0.096)
    static let surface = Color(red: 0.112, green: 0.126, blue: 0.157)
    static let border = Color.white.opacity(0.09)
    static let accent = Color(red: 1.0, green: 0.72, blue: 0.29)
}

struct PageHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 29, weight: .semibold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

struct StudioCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if !title.isEmpty { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(StudioStyle.border) }
    }
}

func filename(_ path: String?) -> String {
    path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
}

func studioTime(_ value: Double) -> String {
    let ms = Int((max(0, value) * 1000).rounded())
    return String(format: "%d:%02d.%03d", ms / 60_000, (ms / 1000) % 60, ms % 1000)
}

extension Color {
    init(studioHex: String) {
        let value = UInt32(studioHex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xffffff
        self.init(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                  blue: Double(value & 255) / 255)
    }

    var studioHex: String {
        guard let value = NSColor(self).usingColorSpace(.sRGB) else { return "#FFFFFF" }
        return String(format: "#%02X%02X%02X", Int((value.redComponent * 255).rounded()),
                      Int((value.greenComponent * 255).rounded()), Int((value.blueComponent * 255).rounded()))
    }
}
