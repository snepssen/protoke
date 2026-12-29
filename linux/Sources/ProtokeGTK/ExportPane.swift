import CGtk
import Foundation
import ProtokeCore

/// Export: how the videos are written, and what became of each song.
extension LinuxStudio {
    func exportInspector() -> Widget {
        let pane = vertical(6)
        let format = choice("Format", "format", [("landscape", "Landscape"), ("portrait", "Portrait")])
        sensitive(format, editable)
        append(pane, section("Video", [format], footer: editable ? nil : "Format is part of preparation. Choose it before preparing a queue."))

        let device = gpuCapabilities["ready"]?.flag == true ? gpuCapabilities["renderer"]?.fields : nil
        let hardware = device.map { "\($0["backend"]?.text ?? "") · \($0["name"]?.text ?? "")\($0["software"]?.flag == true ? " · software" : "")" }
        append(pane, section("Rendering", [
            field("Renderer", menu([("automatic", "Automatic"), ("native", "Native GPU"), ("compatibility", "Compatibility (FFmpeg)")],
                                   selected: settings["renderer"]?.text ?? "automatic") { [weak self] renderer in
                self?.settings["renderer"] = .string(renderer)
                UserDefaults.standard.set(renderer, forKey: "renderBackend")
                self?.refreshPreview()
            }),
            note(hardware ?? gpuCapabilities["problem"]?.text ?? "No native renderer was found. Videos export through Compatibility."),
        ], footer: "Native GPU renders exactly what the preview shows, with every effect. Compatibility is slower: it uses FFmpeg, without the director and with the flat face."))

        let folder = pathRow("Folder", settings["outputDir"]?.text, folders: true, empty: "Beside each song") { [weak self] in
            self?.settings["outputDir"] = $0.map(JSONValue.string)
            onGTK { self?.refresh() }
        }
        sensitive(folder, !running)
        let place = exportIndices.first.flatMap(outputPath).map { [note($0)] } ?? []
        append(pane, section("Destination", [folder] + place, footer: "Existing files are never overwritten without a choice in the queue."))

        var actions: [Widget] = []
        if job != nil {
            if exportIndices.isEmpty || exportsAgain { actions.append(button("Start a New Queue") { [weak self] in self?.reset(keepSongs: false) }) }
            if hasConflicts { actions.append(note("Choose what to do with existing files in the queue.", warning: true)) }
        } else {
            actions.append(note("Prepare the queue in Media first."))
        }
        actions.append(hint(button("Save Portable Project…", enabled: track != nil) { [weak self] in self?.savePortableProject() },
                            "Save the song, timing, look, direction and seeds as a project that reopens exactly"))
        append(pane, section("", actions))
        return pane
    }

    func exportQueue() -> Widget {
        let list = vertical(10)
        guard let job else { return list }
        if job.status == "cancelled" { append(list, textLabel("Render stopped. Completed videos were kept.")) }
        if job.review.contains(where: { ["queued", "failedPrepare"].contains($0?.state) }) {
            append(list, button("Resume or Retry Preparation") { [weak self] in self?.retryPreparation() })
        }
        if job.review.contains(where: { $0?.state == "failedRender" }) {
            append(list, toggle("Retry failed exports", retryExports) { [weak self] on in
                self?.retryExports = on
                onGTK { self?.refresh() }
            })
        }
        for (index, item) in job.review.enumerated() {
            guard let item else { continue }
            let row = vertical(4), title = horizontal()
            let state = textLabel(Self.stateTitle(item))
            gtk_widget_add_css_class(state, item.error == nil ? "dim-label" : "warning")
            gtk_widget_set_hexpand(state, 1)
            append(title, heading(item.name, style: "heading"), state)
            append(row, title)
            if let error = item.error {
                append(row, textLabel(error, wrap: true))
                if item.state == "failedPrepare", error.localizedCaseInsensitiveContains("artwork") {
                    append(row, button("Choose Artwork & Retry…") { [weak self] in
                        guard let self else { return }
                        pick(window, title: "Choose artwork", extensions: Self.images) { [weak self] in
                            if let path = $0.first { self?.retryPreparation(index, cover: path) }
                        }
                    })
                }
            }
            if let output = item.output {
                append(row, note(output))
                if item.state == "exported" {
                    append(title, button("Open Video") { [weak self] in self?.openURL(URL(fileURLWithPath: output)) },
                           button("Show in Files") { [weak self] in self?.openURL(URL(fileURLWithPath: output).deletingLastPathComponent()) })
                } else {
                    append(title, button((item.remaining ?? 0) > 0 ? "Review Words" : "Inspect Timing") { [weak self] in self?.openTrack(index) })
                }
                if exportIndices.contains(index), needsChoice(index) {
                    append(row, field("Existing video", menu([("", "Choose…"), ("keep", "Keep Both"), ("replace", "Replace"), ("skip", "Skip")],
                                                             selected: choices[index] ?? "") { [weak self] selection in
                        self?.choices[index] = selection.isEmpty ? nil : selection
                        onGTK { self?.refresh() }
                    }))
                }
            }
            append(list, row, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
        }
        return list
    }
}
