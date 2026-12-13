#if PROTOKE_FRONTEND_CHECK
import CGtk
import Foundation

/// Drives the real GTK widgets under Xvfb with a generated project.
final class FrontendCheck {
    private weak var studio: LinuxStudio?
    private let output: URL
    private let started = Date()
    private var phase = 0
    private var at = 0.0
    private var previous: Data?
    private var requestedTiming = false

    init(studio: LinuxStudio, output: String) {
        self.studio = studio
        self.output = URL(fileURLWithPath: output)
    }

    private func find(_ root: Widget, named title: String) -> Widget? {
        if g_type_check_instance_is_a(gtkTyped(root), gtk_button_get_type()) != 0,
           let label = gtk_button_get_label(gtkTyped(root)), String(cString: label) == title {
            return root
        }
        var child = gtk_widget_get_first_child(root)
        while let item = child {
            if let found = find(item, named: title) { return found }
            child = gtk_widget_get_next_sibling(item)
        }
        return nil
    }

    private func activate(_ root: Widget, _ label: String) -> Bool {
        guard let item = find(root, named: label), gtk_widget_get_sensitive(item) != 0 else { return false }
        return gtk_widget_activate(item) != 0
    }

    private func finish(_ passed: Bool, message: String) -> Int32 {
        let data = try? JSONSerialization.data(withJSONObject: [
            "passed": passed, "phase": phase, "result": message
        ], options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: output, options: .atomic)
        exit(passed ? 0 : 1)
    }

    func step() -> Int32 {
        guard let studio else { return finish(false, message: "Window closed.") }
        guard Date().timeIntervalSince(started) < 70 else {
            return finish(false, message: studio.error ?? studio.playback?.error ??
                          "Timed out in \(studio.stage.rawValue), job \(studio.job?.status ?? "pending"), renderer \(studio.liveRenderer != nil), frame \(studio.liveFrame != nil), pending \(studio.livePending).")
        }
        switch phase {
        case 0:
            if studio.songs.count == 1, !studio.busy, activate(studio.window, "Continue to Look") { phase = 1 }
        case 1:
            if studio.stage == .look, !studio.busy {
                if !activate(studio.window, "Recognise Lyrics") { studio.prepare() }
                phase = 2
            }
        case 2:
            if studio.stage == .review, !requestedTiming {
                requestedTiming = activate(studio.window, "Inspect Timing")
            }
            if studio.track != nil, studio.playback != nil,
               activate(studio.window, "Live Preview") { phase = 3 }
        case 3:
            if let frame = studio.liveFrame, activate(studio.window, "Play") {
                previous = frame.pixels
                at = studio.cursor
                phase = 4
            }
        case 4:
            if studio.cursor > at + 0.2, let frame = studio.liveFrame, frame.pixels != previous {
                guard studio.playback?.playing == true else { break }
                studio.timeline?.checkLiveIntensity(0.39)
                phase = 5
            }
        case 5:
            if studio.liveIntensity == 0.39, activate(studio.window, "Pause") {
                studio.timeline?.checkLiveSeek(0.55)
                phase = 6
            }
        case 6:
            if abs(studio.cursor - 0.55) < 0.02, studio.liveFrame != nil,
               !studio.livePending, activate(studio.window, "Close Live Preview") {
                phase = 7
            }
        case 7:
            if studio.liveRenderer == nil, activate(studio.window, "Diagnostics…") {
                phase = 8
            }
        case 8:
            let windows = gtk_window_get_toplevels()
            for index in 0..<g_list_model_get_n_items(windows) {
                guard let window = g_list_model_get_item(windows, index) else { continue }
                defer { g_object_unref(window) }
                if let title = gtk_window_get_title(window.assumingMemoryBound(to: GtkWindow.self)),
                   String(cString: title) == "Diagnostics" {
                    return finish(true, message: "GTK prepared the fixture, played live Vulkan readback, applied intensity, paused, sought, closed preview and opened Diagnostics.")
                }
            }
        default: break
        }
        return 1
    }
}
#endif
