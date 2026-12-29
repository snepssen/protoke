import CGtk
import Foundation
import ProtokeCore

/// The one window: workspaces in the header, the permanent preview in the middle, what the
/// workspace edits below it, and its settings at the side.
extension LinuxStudio {
    private static let style = """
    .protoke-stage { background: #000; }
    .protoke-over > label { color: #f2f2f2; }
    .protoke-tag { background: rgba(0,0,0,0.6); color: #ddd; border-radius: 5px; padding: 3px 8px; font-size: 0.85em; }
    .numeric { font-feature-settings: "tnum"; }
    .caption { font-size: 0.85em; }
    """

    func buildWindow() {
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_data(provider, Self.style, -1)
        gtk_style_context_add_provider_for_display(gtk_widget_get_display(window), OpaquePointer(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
        g_object_unref(UnsafeMutableRawPointer(provider))
        if let choice = UserDefaults.standard.string(forKey: "appearance") { applyAppearance(choice) }

        let header = gtk_header_bar_new()!
        gtk_header_bar_pack_start(gtkOpaque(header), menuButton("list-add-symbolic", "Add songs", [
            ("Add Song / Stems…", { [weak self] in self?.importFiles() }),
            ("Add Artwork…", { [weak self] in self?.chooseAsset(.cover) }),
            ("Add Lyrics…", { [weak self] in self?.chooseAsset(.lyrics) }),
            ("Open Project…", { [weak self] in self?.openProject() }),
            ("Save Portable Project…", { [weak self] in self?.savePortableProject() }),
        ]))
        let status = horizontal(4)
        gtk_menu_button_set_has_frame(gtkOpaque(activity), 0)
        let popover = gtk_popover_new()!
        gtk_widget_set_size_request(activityDetails, 360, -1)
        gtk_popover_set_child(gtkTyped(popover), activityDetails)
        gtk_menu_button_set_popover(gtkOpaque(activity), popover)
        append(status, activitySpinner, activity)
        gtk_header_bar_pack_start(gtkOpaque(header), status)
        gtk_widget_add_css_class(tabs, "linked")
        gtk_header_bar_set_title_widget(gtkOpaque(header), tabs)
        gtk_header_bar_pack_end(gtkOpaque(header), menuButton("emblem-system-symbolic", "Settings", [
            ("Render Settings…", { [weak self] in self?.showSettings() }),
            ("Statistics & Presets…", { [weak self] in
                if let self, let api { StatsPanel(studio: self, api: api).present() }
            }),
            ("Diagnostics…", { [weak self] in self?.showDiagnostics() }),
            ("System Appearance", { [weak self] in self?.applyAppearance("system") }),
            ("Light Appearance", { [weak self] in self?.applyAppearance("light") }),
            ("Dark Appearance", { [weak self] in self?.applyAppearance("dark") }),
        ]))
        gtk_header_bar_pack_end(gtkOpaque(header), primary)

        gtk_label_set_selectable(gtkOpaque(noticeText), 1)
        gtk_widget_set_hexpand(noticeText, 1)
        gtk_widget_add_css_class(noticeText, "error")
        margin(notice, 8)
        append(notice, noticeText, iconButton("window-close-symbolic", "Dismiss") { [weak self] in self?.showError(nil) })
        visible(notice, false)

        let centre = gtk_paned_new(GTK_ORIENTATION_VERTICAL)!
        gtk_paned_set_start_child(gtkOpaque(centre), stageView.view)
        gtk_paned_set_end_child(gtkOpaque(centre), lower)
        gtk_paned_set_resize_end_child(gtkOpaque(centre), 0)
        gtk_paned_set_shrink_start_child(gtkOpaque(centre), 0)
        gtk_paned_set_shrink_end_child(gtkOpaque(centre), 0)
        gtk_widget_set_hexpand(centre, 1)
        gtk_widget_set_size_request(inspector, 340, -1)
        // Its controls stretch within the pane. The pane does not stretch.
        gtk_widget_set_hexpand(inspector, 0)
        let columns = horizontal(0)
        gtk_widget_set_vexpand(columns, 1)
        append(columns, centre, gtk_separator_new(GTK_ORIENTATION_VERTICAL), inspector)
        let layout = vertical(0)
        append(layout, notice, columns)

        gtk_window_set_titlebar(gtkTyped(window), header)
        gtk_window_set_title(gtkTyped(window), "Protoke")
        gtk_window_set_default_size(gtkTyped(window), 1240, 800)
        gtk_widget_set_size_request(window, 980, 620)
        gtk_window_set_child(gtkTyped(window), layout)

        let ref = Unmanaged.passUnretained(self).toOpaque()
        protoke_on_key(window, { key, state, data in
            guard let data else { return 0 }
            return Unmanaged<LinuxStudio>.fromOpaque(data).takeUnretainedValue().pressed(Int32(key), state) ? 1 : 0
        }, ref)
        protoke_on_drop(window, { path, last, data in
            guard let data, let path else { return }
            let studio = Unmanaged<LinuxStudio>.fromOpaque(data).takeUnretainedValue()
            if last == 0 { return studio.dropped.append(String(cString: path)) }
            let paths = studio.dropped
            studio.dropped = []
            onGTK { studio.drop(paths) }
        }, ref)
        gtk_window_present(gtkTyped(window))
    }

    private func applyAppearance(_ choice: String) {
        UserDefaults.standard.set(choice, forKey: "appearance")
        protoke_prefer_dark(choice == "dark" ? 1 : choice == "light" ? 0 : -1)
    }

    /// Keys that no focused control has used.
    private func pressed(_ key: Int32, _ state: guint) -> Bool {
        let control = state & GDK_CONTROL_MASK.rawValue != 0, alt = state & GDK_ALT_MASK.rawValue != 0
        switch key {
        case GDK_KEY_space where !control && !alt: togglePlayback()
        case GDK_KEY_F11: toggleFocus()
        case GDK_KEY_Escape where focused: toggleFocus()
        case GDK_KEY_o where control: importFiles()
        case GDK_KEY_s where control: savePortableProject()
        case GDK_KEY_1...GDK_KEY_4 where control:
            let target = Stage.allCases[Int(key - GDK_KEY_1)]
            if canOpen(target) { changeStage(target) }
        case GDK_KEY_l where alt: togglePlayback(word: true)
        case GDK_KEY_Left where alt: if stage == .sync, let focus = track?.focus { selectWord(focus.index - 1) }
        case GDK_KEY_Right where alt: if stage == .sync, track?.focus != nil { saveWord(untimed: false) }
        default: return false
        }
        return true
    }

    func canOpen(_ stage: Stage) -> Bool {
        guard api != nil, !locked else { return false }
        switch stage {
        case .media: return true
        case .sync: return track != nil
        case .studio: return !songs.isEmpty
        case .export: return job != nil
        }
    }

    func showError(_ message: String?, isProblem: Bool = true) {
        gtk_label_set_text(gtkOpaque(noticeText), message ?? "")
        if isProblem { gtk_widget_add_css_class(noticeText, "error") } else { gtk_widget_remove_css_class(noticeText, "error") }
        visible(notice, message != nil)
    }

    // MARK: Drawing the state

    /// Rebuilds the panes around the preview. The preview itself stays.
    func refresh() {
        updateHeader()
        stageView.update()
        timeline = nil
        let isLocked = locked
        replace(lower, stage == .studio ? nil : lowerPane())
        gtk_widget_set_size_request(lower, -1, stage == .sync ? 320 : 230)
        visible(lower, !focused && stage != .studio)
        replace(inspector, scrolled(inspectorPane()))
        visible(inspector, !focused)
        sensitive(lower, !isLocked)
        sensitive(inspector, !isLocked)
    }

    /// Changes a pane's content and keeps how far it was scrolled in the same workspace.
    private func replace(_ pane: Widget, _ content: Widget?) {
        let key = "\(stage.rawValue)-\(inspectorTab)"
        var offset = 0.0
        if let old = gtk_widget_get_first_child(pane) {
            if gtk_widget_get_name(old).map({ String(cString: $0) }) == key,
               g_type_check_instance_is_a(gtkTyped(old), gtk_scrolled_window_get_type()) != 0 {
                offset = gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(gtkOpaque(old)))
            }
            gtk_box_remove(gtkTyped(pane), old)
        }
        guard let content else { return }
        gtk_widget_set_name(content, key)
        gtk_widget_set_hexpand(content, 1)
        append(pane, content)
        guard offset > 0 else { return }
        // The new content has no height before it is laid out.
        g_object_ref(content)
        later(30) {
            if gtk_widget_get_parent(content) != nil { gtk_adjustment_set_value(gtk_scrolled_window_get_vadjustment(gtkOpaque(content)), offset) }
            g_object_unref(content)
        }
    }

    private func scrolled(_ content: Widget) -> Widget {
        margin(content, 14)
        return scrollPanel(content)
    }

    private func lowerPane() -> Widget {
        switch stage {
        case .media: scrolled(queueList())
        case .sync: scrolled(syncEditor())
        case .studio: horizontal()
        case .export: scrolled(exportQueue())
        }
    }

    private func inspectorPane() -> Widget {
        switch stage {
        case .media: mediaInspector()
        case .sync: syncInspector()
        case .studio: studioInspector()
        case .export: exportInspector()
        }
    }

    /// The header follows a running job without touching the panes.
    func updateHeader() {
        clearBox(tabs)
        for item in Stage.allCases {
            let tab = gtk_toggle_button_new_with_label(item.rawValue)!
            gtk_toggle_button_set_active(gtkTyped(tab), item == stage ? 1 : 0)
            sensitive(tab, item == stage || canOpen(item))
            onSignal(tab, "clicked") { [weak self] in onGTK { self?.changeStage(item); self?.updateHeader() } }
            append(tabs, tab)
        }
        clearBox(primary)
        if editable {
            append(primary, button(songs.count > 1 ? "Prepare \(songs.count) Songs" : "Prepare", primary: true, enabled: canPrepare) { [weak self] in self?.prepare() })
        } else if !exportIndices.isEmpty {
            append(primary, button(exportTitle, primary: true, enabled: !locked && !hasConflicts) { [weak self] in self?.export() })
        }
        let status = statusText
        visible(activity, !status.isEmpty)
        visible(activitySpinner, busy || running)
        gtk_menu_button_set_label(gtkOpaque(activity), status)
        updateActivity()
    }

    var exportTitle: String {
        exportCount == 0 ? "Skip Conflicts" : "\(job?.status == "cancelled" ? "Resume" : exportsAgain ? "Export Again" : "Export") \(exportCount) \(exportCount == 1 ? "Video" : "Videos")"
    }

    /// The one line that says where the queue stands.
    private var statusText: String {
        if api == nil { return busy ? "Opening the studio" : "The studio could not start" }
        if cancelling { return "Stopping…" }
        if let job, job.running {
            let count = job.review.count > 1 ? " · \(job.itemIndex + 1) of \(job.review.count)" : ""
            return "\(Self.stageName(job.stage)) \(Int((job.progress * 100).rounded()))%\(count)"
        }
        if awaitingStatus { return "Checking the queue" }
        if !ffmpeg { return "FFmpeg needed" }
        let issues = songs.filter { fileIssue($0) != nil }.count
        if issues > 0 { return "\(issues) file \(issues == 1 ? "issue" : "issues")" }
        guard let job else { return songs.isEmpty ? "" : "Not prepared" }
        switch job.status {
        case "review": return pending > 0 ? "\(pending) \(pending == 1 ? "word" : "words") to review" : "Prepared"
        case "done": return "Exported"
        case "cancelled", "prepareCancelled": return "Stopped"
        case "failed", "partial": return "Finished with problems"
        default: return job.status.capitalized
        }
    }

    private func updateActivity() {
        clearBox(activityDetails)
        append(activityDetails, heading("Activity", style: "heading"))
        guard let job else {
            return append(activityDetails, note(!ffmpeg && api != nil ? defaults["ffmpegHint"]?.text ?? "Install FFmpeg with libass support." : "Nothing is running."))
        }
        if job.running {
            let bar = gtk_progress_bar_new()!
            let total = Double(max(1, job.review.count))
            gtk_progress_bar_set_fraction(gtkOpaque(bar), min(1, max(0, (Double(job.itemIndex) + job.progress) / total)))
            append(activityDetails, textLabel("\(Self.stageName(job.stage)) · \(job.current)", wrap: true), bar,
                   button(cancelling ? "Stopping…" : "Stop", enabled: !cancelling) { [weak self] in self?.cancel() })
        }
        for (index, item) in job.review.enumerated() {
            guard let item else { continue }
            let state = job.running && index == job.itemIndex ? Self.stageName(job.stage) : Self.stateTitle(item)
            append(activityDetails, textLabel("\(item.name) · \(state)", wrap: true))
        }
        if !job.log.isEmpty { append(activityDetails, note(job.log.suffix(6).joined(separator: "\n"))) }
    }

    static func stateTitle(_ item: RenderSummary) -> String {
        if let count = item.remaining, count > 0 { return "\(count) to review" }
        return switch item.state {
        case "queued": "Waiting"
        case "preparing": "Preparing"
        case "failedPrepare": "Couldn’t prepare"
        case "failedRender": "Export failed"
        case "exporting": "Exporting"
        case "exported": "Exported"
        case "skipped": "Skipped"
        default: "Ready"
        }
    }

    private static func stageName(_ stage: String) -> String {
        switch stage {
        case "queued", "preparingAudio": "Preparing audio"
        case "separating": "Isolating vocals"
        case "transcribing": "Recognising vocals"
        case "matching": "Matching lyrics"
        case "acoustic": "Listening to the performance"
        case "direction": "Planning visual direction"
        case "articulation": "Analysing articulation"
        case "reconstructing": "Reconstructing the performance"
        case "refining": "Refining timing"
        case "karaoke": "Preparing karaoke"
        default: stage.capitalized
        }
    }

    // MARK: Controls shared by the inspectors

    func filename(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

    /// A file or folder that can be chosen and cleared.
    func pathRow(_ label: String, _ path: String?, _ extensions: [String] = [], folders: Bool = false, empty: String,
                 change: @escaping (String?) -> Void) -> Widget {
        let row = horizontal(6)
        let choose = button(path.map(filename) ?? empty) { [weak self] in
            guard let self else { return }
            pick(window, title: label, folders: folders, extensions: extensions) { [weak self] files in
                guard let file = files.first else { return }
                change(file)
                self?.refresh()
            }
        }
        if let text = gtk_button_get_child(gtkTyped(choose)) {
            gtk_label_set_ellipsize(gtkOpaque(text), PANGO_ELLIPSIZE_MIDDLE)
            gtk_label_set_max_width_chars(gtkOpaque(text), 22)
        }
        if let path { gtk_widget_set_tooltip_text(choose, path) }
        append(row, textLabel(label), choose)
        if path != nil {
            append(row, iconButton("edit-clear-symbolic", "Clear \(label.lowercased())") { [weak self] in
                change(nil)
                onGTK { self?.refresh() }
            })
        }
        return row
    }

    func group(_ title: String, _ widgets: [Widget]) -> Widget {
        disclosure(title, widgets, open: opened.contains(title)) { [weak self] isOpen in
            if isOpen { self?.opened.insert(title) } else { self?.opened.remove(title) }
        }
    }

    func choice(_ label: String, _ key: String, _ values: [(key: String, title: String)], rebuild: Bool = false) -> Widget {
        field(label, menu(values, selected: settings[key]?.text ?? values.first?.key ?? "") { [weak self] in
            self?.set(key, .string($0), rebuild: rebuild)
        })
    }

    func flag(_ label: String, _ key: String, rebuild: Bool = false) -> Widget {
        toggle(label, settings[key]?.flag == true) { [weak self] in self?.set(key, .bool($0), rebuild: rebuild) }
    }

    func amount(_ label: String, _ key: String, _ fallback: Double, _ range: ClosedRange<Double> = 0...1) -> Widget {
        rangeField(label, value: settings[key]?.number ?? fallback, range: range, format: percent) { [weak self] in self?.set(key, .number($0)) }
    }
}

func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
