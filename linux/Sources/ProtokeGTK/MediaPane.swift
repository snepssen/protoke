import CGtk
import Foundation
import ProtokeBackend
import ProtokeCore
import ProtokeProject

/// Media: the songs in the queue, what was found beside each, and what preparing them does.
extension LinuxStudio {
    func queueList() -> Widget {
        let list = vertical(10)
        if songs.isEmpty { append(list, note("No songs yet. Use Add, or drop a song, its stems or a project onto the window.")) }
        for (index, song) in songs.enumerated() {
            let row = vertical(5), title = horizontal()
            let isPreviewed = previewSong?.id == song.id
            let label = heading(song.name, style: "heading")
            gtk_label_set_ellipsize(gtkOpaque(label), PANGO_ELLIPSIZE_END)
            let state = job?.review.indices.contains(index) == true ? job?.review[index].map(Self.stateTitle) : nil
            let detail = note(fileIssue(song) ?? state ?? "", warning: fileIssue(song) != nil)
            gtk_widget_set_hexpand(detail, 1)
            append(title, label, detail)
            if songs.count > 1, !isPreviewed {
                append(title, button("Show") { [weak self] in
                    guard let self else { return }
                    if job != nil { return openTrack(index, reveal: .media) }
                    previewSongID = song.id
                    onGTK { self.refresh() }
                })
            }
            let edits = horizontal()
            append(edits, hint(toggle("Character", song.face) { [weak self] face in self?.change(song) { $0.face = face } },
                               "Let Automatic composition include the protogen for this song"),
                   iconButton("list-remove-symbolic", "Remove \(song.name) from the queue") { [weak self] in
                       self?.songs.removeAll { $0.id == song.id }
                       onGTK { self?.refresh() }
                   })
            sensitive(edits, editable)
            append(title, edits)

            let files = gtk_flow_box_new()!
            gtk_flow_box_set_selection_mode(gtkOpaque(files), GTK_SELECTION_NONE)
            gtk_flow_box_set_max_children_per_line(gtkOpaque(files), 4)
            gtk_flow_box_set_column_spacing(gtkOpaque(files), 8)
            let hasPasted = song.lyricsText?.isEmpty == false
            for item in [
                pathRow(song.isFound(.cover) ? "Artwork (found)" : "Artwork", song.cover, Self.images, empty: settings["cover"]?.text == nil ? "Add Artwork…" : "Shared") { [weak self] path in
                    self?.change(song) { $0.choose(.cover, path) }
                },
                pathRow(song.isFound(.lyrics) ? "Lyrics (found)" : "Lyrics", song.lyrics, Self.lyrics, empty: hasPasted ? "Pasted" : settings["lyricsFile"]?.text == nil ? "Add Lyrics…" : "Shared") { [weak self] path in
                    self?.change(song) { $0.choose(.lyrics, path) }
                },
                song.stems.isEmpty ? pathRow("Vocal stem", song.vocals, Self.audio, empty: "Find or separate") { [weak self] path in
                    self?.change(song) { $0.choose(.vocals, path) }
                } : hint(button("Use Only the Master") { [weak self] in
                    self?.change(song) { ($0.stems, $0.notes) = ([], []) }
                    onGTK { self?.refresh() }
                }, "Leave the supplied stems out"),
                button(hasPasted ? "Edit Lyrics…" : "Paste Lyrics…") { [weak self] in self?.writeLyrics(song) },
            ] { gtk_flow_box_insert(gtkOpaque(files), item, -1) }
            sensitive(files, editable)
            append(row, title, files)

            let found = [("cover", "Artwork"), ("lyrics", "Written lyrics"), ("vocals", "Isolated vocals")].compactMap { key, title -> Widget? in
                guard editable, let files = song.alternatives?[key], !files.isEmpty else { return nil }
                let selected = key == "cover" ? song.cover : key == "lyrics" ? song.lyrics : song.vocals
                return field(title, menu([("", "None")] + files.map { ($0, filename($0)) }, selected: selected ?? "") { [weak self] file in
                    self?.change(song) {
                        if let asset = Song.Asset(rawValue: key) { $0.choose(asset, file.isEmpty ? nil : file) }
                    }
                    onGTK { self?.refresh() }
                })
            }
            if !song.stems.isEmpty { append(row, note("Stems · " + song.stems.map { ImportPlan.title($0.role) }.joined(separator: " · "))) }
            for text in song.notes { append(row, note(text)) }
            if !found.isEmpty { append(row, section("", [note("More than one file could belong to this song.")] + found)) }
            append(list, row, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
        }
        return list
    }

    private func writeLyrics(_ song: Song) {
        let input = gtk_text_view_new()!
        let buffer = gtk_text_view_get_buffer(gtkTyped(input))!
        gtk_text_buffer_set_text(buffer, song.lyricsText ?? "", -1)
        gtk_text_view_set_wrap_mode(gtkTyped(input), GTK_WRAP_WORD_CHAR)
        name(input, "Written lyrics")
        let area = scrollPanel(input)
        gtk_widget_set_size_request(area, 420, 260)
        showDialog(window, title: "Written Lyrics", content: area, actions: ["Use Lyrics"], defaultResponse: 0) { [weak self] _ in
            var first = GtkTextIter(), last = GtkTextIter()
            gtk_text_buffer_get_bounds(buffer, &first, &last)
            guard let text = gtk_text_buffer_get_text(buffer, &first, &last, 0) else { return }
            defer { g_free(text) }
            let written = String(cString: text)
            self?.change(song) { $0.lyricsText = written.isEmpty ? nil : written }
            onGTK { self?.refresh() }
        }
    }

    func mediaInspector() -> Widget {
        let pane = vertical(6)
        if let job {
            var rows = job.review.compactMap { $0 }.map { textLabel("\($0.name) · \(Self.stateTitle($0))", wrap: true) }
            if job.review.contains(where: { ["failedPrepare", "queued"].contains($0?.state) }) {
                rows.append(button("Retry Unfinished Preparation") { [weak self] in self?.retryPreparation() })
            }
            rows.append(button("Edit Queue and Prepare Again…") { [weak self] in self?.reset(keepSongs: true) })
            append(pane, section("Preparation", rows, footer: "Prepared. Sync and Studio edits reuse this analysis. Preparing again reuses matching transcripts and evidence."))
        } else if let jobID {
            append(pane, button("Refresh Status") { [weak self] in self?.poll(jobID) })
        }
        let shared = section("Shared files", [
            pathRow("Artwork", settings["cover"]?.text, Self.images, empty: "Choose…") { [weak self] in self?.settings["cover"] = $0.map(JSONValue.string) },
            pathRow("Lyrics", settings["lyricsFile"]?.text, Self.lyrics, empty: "Choose…") { [weak self] in self?.settings["lyricsFile"] = $0.map(JSONValue.string) },
        ], footer: "Used by songs that have none of their own.")
        var analysis = [
            textLabel(tool("engines") ?? "No recogniser is set up. Choose Set Up in Render Settings, or use written timing.", wrap: true),
            flag("Separate vocals when no stem is supplied", "separateVocals", rebuild: true),
        ]
        if settings["separateVocals"]?.flag == true {
            analysis.append(note(tool("separators") ?? "The separation model is not set up. The original mix is used."))
        }
        let tempo = settings["bpm"]?.number ?? 0
        let beats = gtk_spin_button_new_with_range(40, 240, 1)!
        gtk_spin_button_set_value(gtkOpaque(beats), tempo > 0 ? tempo : 120)
        onSignal(beats, "value-changed") { [weak self] in self?.settings["bpm"] = .number(gtk_spin_button_get_value(gtkOpaque(beats))) }
        analysis.append(group("Analysis options", [
            choice("Stem sources", "stemMode", [("automatic", "Automatic · supplied stems"), ("master", "Master only"), ("supplied", "Supplied stems"),
                                                ("two-stem", "Separate vocals and accompaniment")]),
            choice("Musical analysis", "acousticQuality", [("standard", "Standard · 20 ms"), ("detailed", "Detailed · 10 ms")]),
            toggle("Detect tempo automatically", tempo == 0) { [weak self] in
                self?.settings["bpm"] = .number($0 ? 0 : 120)
                onGTK { self?.refresh() }
            },
        ] + (tempo > 0 ? [field("Tempo (BPM)", beats)] : []) + [
            flag("Keep the isolated vocal beside the song", "keepVocalStem"), flag("Reuse existing word-timed transcripts", "reuseJson"),
        ]))
        if settings["automationPreset"]?.text ?? "off" != "off" {
            analysis.append(button("Prepare Without Recognising Lyrics", enabled: canPrepare) { [weak self] in self?.prepare(recognise: false) })
        }
        let work = section("Analysis", analysis, footer: "Prepare recognises and aligns lyrics, then analyses music, stems and artwork.")
        for part in [shared, work] {
            sensitive(part, editable)
            append(pane, part)
        }
        if !ffmpeg, api != nil { append(pane, note(defaults["ffmpegHint"]?.text ?? "Install FFmpeg with libass support.", warning: true)) }
        return pane
    }

    private func tool(_ key: String) -> String? {
        defaults[key]?.array?.compactMap(\.fields).first { $0["available"]?.flag == true }?["label"]?.text.map { "Available · \($0)" }
    }
}

/// The files a project cannot open without, and a way to point out where they are now.
final class RelinkPanel {
    private let studio: LinuxStudio
    private let manifest: URL
    private var missing: [ProjectRelink.Missing]
    private let window: Widget
    private let rows = vertical(10)
    private let issue = note("", warning: true)

    init(studio: LinuxStudio, manifest: URL, missing: [ProjectRelink.Missing]) {
        (self.studio, self.manifest, self.missing) = (studio, manifest, missing)
        window = panelWindow(studio.window, title: "Locate Missing Files", width: 480, height: 320)
    }

    func present() {
        let layout = vertical()
        margin(layout, 18)
        append(layout, textLabel("Some files of “\(manifest.deletingLastPathComponent().lastPathComponent)” have moved or changed. "
            + "Show Protoke where one is now, and it looks for the others beside it.", wrap: true), scrollPanel(rows), issue)
        gtk_window_set_child(gtkTyped(window), layout)
        rebuild()
        presentPanel(window, ownedBy: self)
    }

    private func rebuild() {
        clearBox(rows)
        for file in missing {
            let row = horizontal(), name = vertical(2)
            append(name, textLabel(file.title), note(file.isChanged ? "\(file.name) has changed" : file.name))
            gtk_widget_set_hexpand(name, 1)
            append(row, name, button("Locate…") { [weak self] in self?.locate(file) })
            append(rows, row)
        }
    }

    private func locate(_ file: ProjectRelink.Missing) {
        let kind = (file.name as NSString).pathExtension.lowercased(), manifest = manifest
        pick(window, title: "Locate \(file.title)", extensions: kind.isEmpty ? [] : [kind]) { [weak self] paths in
            guard let self, let path = paths.first else { return }
            sensitive(rows, false)
            studio.quietly({ try ProjectRelink.locate(file.id, at: path, in: manifest) }) { [weak self] result in
                guard let self else { return }
                sensitive(rows, true)
                switch result {
                case .success(let left) where left.isEmpty:
                    let studio = studio
                    gtk_window_destroy(gtkTyped(window))
                    studio.addSongs([manifest.deletingLastPathComponent().path])
                case .success(let left):
                    missing = left
                    gtk_label_set_text(gtkOpaque(issue), "")
                    rebuild()
                case .failure(let error): gtk_label_set_text(gtkOpaque(issue), error.localizedDescription)
                }
            }
        }
    }
}
