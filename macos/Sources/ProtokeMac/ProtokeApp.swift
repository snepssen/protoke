import AppKit
import SwiftUI
import ProtokeCore
import AVKit

@main
struct ProtokeApp: App {
    @NSApplicationDelegateAdaptor(StudioDelegate.self) private var delegate
    @State private var studio = StudioModel()

    init() {
        // Windows saved by an earlier version, which could have many, could leave this one without any.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        // One song, one window: a group would add a tab for every file opened from Finder.
        Window("Protoke", id: "studio") {
            StudioWindow(studio: studio)
                .onAppear {
                    delegate.studio = studio
                    // Unstructured: an open-file event must not cancel the service launch.
                    Task { await studio.connect() }
                }
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Song / Stems…") { studio.importFiles() }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(studio.api == nil || !studio.canEditFiles)
                Button("Add Artwork…") { studio.choose(.cover) }
                    .disabled(studio.previewSong == nil || !studio.canEditFiles)
                Button("Add Lyrics…") { studio.choose(.lyrics) }
                    .disabled(studio.previewSong == nil || !studio.canEditFiles)
                Button("Open Project…") {
                    if let path = FilePicker.choose(folders: true).first { Task { await studio.addFolder(path) } }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(studio.api == nil || !studio.canEditFiles)
            }
            CommandMenu("Workspace") {
                ForEach(Array(StudioStep.workspaces.enumerated()), id: \.element) { offset, step in
                    Button(step.title) { studio.changeStep(step) }
                        .keyboardShortcut(KeyEquivalent(Character(String(offset + 1))), modifiers: .command)
                }
                Divider()
                Button(studio.focusPreview ? "Exit Full-Screen Preview" : "Full-Screen Preview") { studio.toggleFocusPreview() }
                    .disabled(studio.gpuProof == nil)
            }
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

    /// Finder "Open With", a dropped Dock icon and `open -a Protoke file`.
    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.map(\.path)
        Task { @MainActor in
            for _ in 0..<120 where studio?.api == nil { try? await Task.sleep(for: .milliseconds(250)) }
            await studio?.addDropped(paths)
        }
    }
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

struct RenderedPreviewPlayer: NSViewRepresentable {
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

/// Protoke's colours, resolved against the window's appearance the way Voice
/// Forge's Theme does: one dynamic value per role, so light and dark follow
/// the system or the Appearance setting without threading a palette. The
/// preview canvas stays black in both.
enum StudioStyle {
    private static func dynamic(dark: UInt32, light: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        })
    }

    static let background = dynamic(dark: 0x15171E, light: 0xF6F5F2)
    static let sidebar = dynamic(dark: 0x111319, light: 0xEDECE8)
    static let surface = dynamic(dark: 0x1D2028, light: 0xFFFFFF)
    static let border = dynamic(dark: 0xFFFFFF, light: 0x000000, alpha: 0.09)
    static let accent = dynamic(dark: 0xFFB84A, light: 0xB36B00)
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
