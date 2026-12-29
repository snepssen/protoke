import CGtk
import Foundation
import ProtokeBackend
import ProtokeCore
import ProtokeProject

/// Add Song / Stems: how many songs, from what kind of audio, and what each file is.
final class ImportPanel {
    private let studio: LinuxStudio
    private var mode: ImportPlan.Mode, source = ImportPlan.Source.master
    private var paths: [String]
    private var plan: ImportPlan?
    private let window: Widget
    private let content = vertical(12)
    private let issue = note("", warning: true)
    private var busy = false

    init(studio: LinuxStudio, paths: [String]) {
        (self.studio, self.paths, mode) = (studio, paths, paths.isEmpty ? .single : .batch)
        window = panelWindow(studio.window, title: "Add Song / Stems", width: 680, height: 560)
    }

    func present() {
        let layout = vertical()
        margin(layout, 18)
        gtk_widget_set_vexpand(content, 1)
        append(layout, content, issue)
        gtk_window_set_child(gtkTyped(window), layout)
        rebuild()
        presentPanel(window, ownedBy: self)
        if !paths.isEmpty { replan() }
    }

    private var explanation: String {
        switch (mode, source) {
        case (.single, .master): "One finished recording."
        case (.single, .stems): "All files belong to one song. Add its master as well if you have it. Otherwise Protoke mixes the stems."
        case (.batch, .master): "Every file is a song of its own."
        case (.batch, .stems): "Files are grouped into songs by their names and folders. Check the groups before adding them."
        }
    }

    private func rebuild() {
        clearBox(content)
        append(content, field("Processing", segmented([("single", "Single song"), ("batch", "Batch")], selected: mode.rawValue) { [weak self] key in
            guard let self, let mode = ImportPlan.Mode(rawValue: key), mode != self.mode else { return }
            self.mode = mode
            choicesChanged()
        }), field("Audio", segmented([("master", "Master"), ("stems", "My own stems")], selected: source.rawValue) { [weak self] key in
            guard let self, let source = ImportPlan.Source(rawValue: key), source != self.source else { return }
            self.source = source
            choicesChanged()
        }), note(explanation))
        let choose = horizontal()
        append(choose, button(plan == nil ? "Choose Files…" : "Add Files…") { [weak self] in
            guard let self else { return }
            pick(window, title: "Choose audio", multiple: true, extensions: LinuxStudio.audio) { [weak self] in self?.add($0) }
        })
        if mode == .batch || source == .stems {
            append(choose, button(plan == nil ? "Choose Folder…" : "Add Folder…") { [weak self] in
                guard let self else { return }
                pick(window, title: "Choose a folder of audio", folders: true) { [weak self] in self?.add($0) }
            })
        }
        if busy { append(choose, spinner()) }
        append(content, choose)
        if let plan {
            if let question = plan.question { append(content, ask(question, plan)) }
            let list = vertical(12)
            for song in plan.songs {
                let part = vertical(4)
                append(part, heading(song, style: "heading"))
                for file in plan.files(of: song) { append(part, row(file, plan)) }
                for text in plan.notes(song) { append(part, note(text)) }
                append(list, part)
            }
            let left = plan.files.filter { $0.role == "none" && !plan.songs.contains($0.song) }
            if !left.isEmpty { append(list, heading("Left out", style: "heading")); add(list, left.map { row($0, plan) }) }
            let scroll = scrollPanel(list)
            gtk_widget_set_vexpand(scroll, 1)
            append(content, scroll)
            for problem in plan.problems { append(content, note(problem, warning: true)) }
        }
        let actions = horizontal(), count = plan?.songs.count ?? 0
        gtk_widget_set_halign(actions, GTK_ALIGN_END)
        append(actions, button("Cancel") { [weak self] in self.map { gtk_window_destroy(gtkTyped($0.window)) } },
               button(count > 1 ? "Add \(count) Songs" : "Add Song", primary: true, enabled: plan?.canImport == true) { [weak self] in self?.finish() })
        append(content, actions)
        sensitive(content, !busy)
    }

    private func ask(_ question: ImportPlan.Question, _ plan: ImportPlan) -> Widget {
        let isStems = question == .stems, part = vertical(6), answers = horizontal()
        append(answers, button(isStems ? "Group Them as Stems" : "Yes, They Are Its Stems") { [weak self] in self?.answer(true) },
               button(isStems ? "Each Is a Song" : "No, Add \(plan.songs.count) Songs") { [weak self] in self?.answer(false) })
        append(part, heading(isStems ? "Some of these files look like stems of the same song." : "Do these files belong to one song?", style: "heading"), answers)
        return part
    }

    private func row(_ file: ImportPlan.File, _ plan: ImportPlan) -> Widget {
        let row = horizontal(), label = textLabel(file.name)
        gtk_label_set_ellipsize(gtkOpaque(label), PANGO_ELLIPSIZE_MIDDLE)
        gtk_widget_set_hexpand(label, 1)
        append(row, hint(label, file.path))
        if file.isFound { append(row, note("Found beside the stems")) }
        if let seconds = file.seconds { append(row, note(clock(seconds))) }
        guard plan.source == .stems else { return row }
        let role = menu((file.role.isEmpty ? [("", "Choose…")] : []) + ImportPlan.roles.map { ($0.id, $0.title) }, selected: file.role) { [weak self] key in
            self?.plan?.assign(file.path, role: key)
            onGTK { self?.rebuild() }
        }
        name(role, "Role of \(file.name)")
        append(row, role)
        if plan.mode == .batch, plan.songs.count > 1 {
            let songs = plan.songs.contains(file.song) ? plan.songs : plan.songs + [file.song]
            let song = menu(songs.map { ($0, $0) }, selected: file.song) { [weak self] key in
                self?.plan?.move(file.path, to: key)
                onGTK { self?.rebuild() }
            }
            name(song, "Song of \(file.name)")
            append(row, song)
        }
        sensitive(row, plan.question == nil)
        return row
    }

    // MARK: Work

    private func work<Value>(_ operation: @escaping (StudioClient) async throws -> Value, next: @escaping (Value) -> Void) {
        guard let api = studio.api, !busy else { return }
        busy = true
        gtk_label_set_text(gtkOpaque(issue), "")
        onGTK { self.rebuild() }
        studio.quietly({ try await operation(api) }) { [weak self] result in
            guard let self else { return }
            busy = false
            switch result {
            case .success(let value): next(value)
            case .failure(let error): gtk_label_set_text(gtkOpaque(issue), error.localizedDescription)
            }
            rebuild()
        }
    }

    private func accept(_ plan: ImportPlan) { (self.plan, mode, source) = (plan, plan.mode, plan.source) }
    private func choicesChanged() { if paths.isEmpty { onGTK { self.rebuild() } } else { replan() } }

    private func replan() {
        let (paths, mode, source) = (paths, mode, source)
        work({ try await $0.importPlan(paths, mode: mode, source: source) }) { [weak self] in self?.accept($0) }
    }

    private func add(_ more: [String]) {
        guard !more.isEmpty else { return }
        paths += more
        guard let plan else { return replan() }
        work({ try await $0.importPlan(plan, adding: more) }) { [weak self] in self?.accept($0) }
    }
    private func add(_ list: Widget, _ rows: [Widget]) { for row in rows { append(list, row) } }

    private func answer(_ together: Bool) {
        guard let plan else { return }
        work({ try await $0.importPlan(plan, together: together) }) { [weak self] in self?.accept($0) }
    }

    private func finish() {
        guard let plan else { return }
        work({ try await $0.importSongs(plan) }) { [weak self] songs in
            guard let self else { return }
            let studio = studio
            gtk_window_destroy(gtkTyped(window))
            onGTK { studio.addFound(songs) }
        }
    }
}
