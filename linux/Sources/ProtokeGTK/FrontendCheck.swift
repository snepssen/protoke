#if PROTOKE_FRONTEND_CHECK
import CGtk
import Foundation
import ProtokeCore

/// Drives the real GTK widgets under Xvfb with a generated project.
final class FrontendCheck {
    private unowned let studio: LinuxStudio
    private let output: URL
    private var began = Date()
    private var step = 0
    private var at = 0.0
    private var previous: Data?
    private var baseline: StudioSettings = [:]
    private var word = 0

    /// Each step waits until it returns true.
    private lazy var steps: [(String, (LinuxStudio) -> Bool)] = [
        ("add a song", { $0.songs.count == 1 && !$0.busy }),
        ("ask what new files are", { $0.importFiles(); return true }),
        ("close the import window", { [unowned self] _ in panel("Add Song / Stems") { self.picture("import") } }),
        ("prepare", { [unowned self] in picture("media") && activate($0.window, "Prepare") }),
        ("open the prepared song", { $0.track != nil && !$0.busy && $0.liveFrame != nil && !$0.previewBusy }),
        ("play", { [unowned self] in
            previous = $0.liveFrame?.pixels
            at = $0.cursor
            $0.togglePlayback()
            return $0.playback?.playing == true
        }),
        ("move the picture", { [unowned self] in $0.cursor > at + 0.2 && $0.liveFrame?.pixels != previous }),
        ("keep playing in another workspace", { [unowned self] studio in
            at = studio.cursor
            studio.changeStage(studio.stage == .studio ? .sync : .studio)
            return studio.playback?.playing == true && studio.liveRenderer != nil
        }),
        ("play on", { [unowned self] in $0.cursor > at + 0.1 }),
        ("pause and seek", { $0.scrubForCheck(0.55) }),
        ("open Studio", { $0.changeStage(.studio); return $0.stage == .studio && abs($0.cursor - 0.55) < 0.02 }),
        ("change the look", { [unowned self] studio in
            guard !studio.livePending, !studio.previewBusy, picture("studio") else { return false }
            previous = studio.liveFrame?.pixels
            baseline = studio.settings
            studio.set("lineCount", .number(1))
            studio.set("sizeMode", .string("big"), rebuild: true)
            return true
        }),
        ("draw the new look", { [unowned self] in !$0.previewBusy && $0.liveLook == $0.appliedLook && $0.liveFrame?.pixels != previous }),
        ("show Fixed Focus", { [unowned self] studio in
            guard !studio.livePending, !studio.previewBusy, picture("look") else { return false }
            previous = studio.liveFrame?.pixels
            studio.set("lyricDisplay", .string("focus"), rebuild: true)
            return true
        }),
        ("draw Fixed Focus", { [unowned self] in !$0.previewBusy && !$0.livePending && $0.liveLook == $0.appliedLook && $0.liveFrame?.pixels != previous }),
        ("drag its text", { [unowned self] studio in
            guard picture("focus") else { return false }
            previous = studio.liveFrame?.pixels
            return studio.stageView.checkDrag(0.1, -0.3) && abs((studio.settings["focusX"]?.number ?? 0) - 0.4) < 0.002 && abs((studio.settings["focusY"]?.number ?? 0) - 0.44) < 0.002
        }),
        ("draw it there", { [unowned self] in
            !$0.previewBusy && !$0.livePending && $0.liveLook == $0.appliedLook && $0.liveFrame?.pixels != previous && picture("focus-moved")
        }),
        ("show lines again", { $0.set("lyricDisplay", .string("lines"), rebuild: true); return true }),
        ("turn on the director", { studio in
            guard !studio.previewBusy else { return false }
            studio.set("director", .bool(true), rebuild: true)
            studio.inspectorTab = "effects"
            return true
        }),
        ("regenerate", { [unowned self] studio in
            guard !studio.directing, !studio.previewBusy, studio.directorSummary != nil, picture("direction") else { return false }
            at = studio.settings["directorSeed"]?.number ?? 0
            return activate(studio.window, "Regenerate")
        }),
        ("get another arrangement", { [unowned self] in !$0.directing && !$0.previewBusy && $0.settings["directorSeed"]?.number != at }),
        ("show the character", { studio in
            studio.set("compositionMode", .string("protogen"), rebuild: true)
            studio.set("faceStyle", .string("matrix"))
            studio.set("faceVisor", .string("curved"))
            studio.inspectorTab = "character"
            return true
        }),
        ("draw the character", { [unowned self] in
            !$0.directing && !$0.previewBusy && !$0.livePending && $0.liveLook == $0.appliedLook && $0.liveDirection == $0.appliedDirection && picture("character")
        }),
        ("show effects", { [unowned self] in $0.inspectorTab = "effects"; $0.refresh(); return true }),
        ("select a word", { [unowned self] studio in
            guard picture("effects") else { return false }
            studio.changeStage(.sync)
            word = (studio.track?.focus?.index == 1) ? 0 : 1
            studio.selectWord(word)
            return true
        }),
        ("move and save it", { [unowned self] studio in
            guard !studio.busy, let focus = studio.track?.focus, focus.index == word, picture("sync") else { return false }
            studio.scrub(focus.start + 0.01)
            guard activate(studio.window, "Set Start at Playhead") else { return false }
            at = studio.timing?.start ?? 0
            return at > focus.start && (activate(studio.window, "Save Timing") || activate(studio.window, "Save & Next"))
        }),
        ("keep the correction", { [unowned self] in !$0.busy && abs(($0.track?.words[word].start ?? 0) - at) < 0.002 }),
        ("full screen", { $0.toggleFocus(); return $0.focused }),
        ("leave full screen", { $0.toggleFocus(); return !$0.focused }),
        ("open Export", { $0.changeStage(.export); return $0.stage == .export }),
        ("export", { [unowned self] in picture("export") && activate($0.window, "Export 1 Video") }),
        ("finish the video", { [unowned self] studio in
            guard studio.job?.status == "done", !studio.busy, let video = studio.job?.review.first??.output, picture("exported") else { return false }
            return (FileManager.default.contents(atPath: video)?.count ?? 0) > 10_000 && find(studio.window, named: "Open Video") != nil
        }),
        ("open Render Settings", { [unowned self] in guard picture("export") else { return false }; $0.showSettings(); return true }),
        ("close Render Settings", { [unowned self] _ in panel("Render Settings") { self.picture("settings") } }),
        ("open Diagnostics", { $0.showDiagnostics(); return true }),
        ("close Diagnostics", { [unowned self] _ in panel("Diagnostics") { true } }),
    ]

    init(studio: LinuxStudio, output: String) {
        self.studio = studio
        self.output = URL(fileURLWithPath: output)
    }

    private func find(_ root: Widget, named title: String) -> Widget? {
        if g_type_check_instance_is_a(gtkTyped(root), gtk_button_get_type()) != 0,
           let label = gtk_button_get_label(gtkTyped(root)), String(cString: label) == title { return root }
        var child = gtk_widget_get_first_child(root)
        while let item = child {
            if let found = find(item, named: title) { return found }
            child = gtk_widget_get_next_sibling(item)
        }
        // The header is not a child of the window's content.
        if root == studio.window, let bar = gtk_window_get_titlebar(gtkTyped(root)) { return find(bar, named: title) }
        return nil
    }

    private func activate(_ root: Widget, _ label: String) -> Bool {
        guard let item = find(root, named: label), gtk_widget_get_sensitive(item) != 0 else { return false }
        return gtk_widget_activate(item) != 0
    }

    private var photographed: [String: Date] = [:]

    /// Asks the script outside for a picture of the screen, and gives it time to take one.
    private func picture(_ name: String) -> Bool {
        let request = output.deletingLastPathComponent().appendingPathComponent("picture-\(name)")
        guard let asked = photographed[name] else {
            photographed[name] = Date()
            try? Data().write(to: request)
            return false
        }
        return Date().timeIntervalSince(asked) > 1.2
    }

    private func panel(_ title: String, _ ready: () -> Bool) -> Bool {
        let windows = gtk_window_get_toplevels()
        for index in 0..<g_list_model_get_n_items(windows) {
            guard let window = g_list_model_get_item(windows, index) else { continue }
            defer { g_object_unref(window) }
            let typed = window.assumingMemoryBound(to: GtkWindow.self)
            guard let name = gtk_window_get_title(typed), String(cString: name) == title, ready() else { continue }
            gtk_window_destroy(typed)
            return true
        }
        return false
    }

    private func finish(_ passed: Bool, _ message: String) -> Int32 {
        let performed = Dictionary(uniqueKeysWithValues: (studio.api?.performed ?? [:]).map { ($0.key.rawValue, $0.value.rawValue) })
        let data = try? JSONSerialization.data(withJSONObject: [
            "passed": passed, "steps": step, "result": message, "nativeOnly": studio.api?.isNativeOnly ?? false, "performed": performed,
        ], options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: output, options: .atomic)
        exit(passed ? 0 : 1)
    }

    func advance() -> Int32 {
        guard step < steps.count else { return finish(true, "Every step passed: " + steps.map(\.0).joined(separator: ", ") + ".") }
        let (name, attempt) = steps[step]
        // A performance takes four cores without a graphics card about 0.4 s a frame, and this exports five seconds.
        if Date().timeIntervalSince(began) > (name == "finish the video" ? 300 : name == "open the prepared song" ? 45 : 20) {
            return finish(false, "Could not \(name). Stage \(studio.stage.rawValue), job \(studio.job?.status ?? "none"), busy \(studio.busy), "
                + "preview \(studio.previewFallback ?? studio.previewIssue ?? "no message"), sound \(studio.playback?.error ?? "no message"), notice \(studio.noticeForCheck).")
        }
        if attempt(studio) {
            step += 1
            began = Date()
        }
        return 1
    }
}

extension LinuxStudio {
    var noticeForCheck: String { gtk_label_get_text(gtkOpaque(noticeText)).map { String(cString: $0) } ?? "" }

    func scrubForCheck(_ time: Double) -> Bool {
        stageView.checkSeek(time)
        return playback?.playing == false && abs(cursor - time) < 0.02
    }
}
#endif
