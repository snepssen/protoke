import CGtk
import Foundation
import ProtokeCore

extension LinuxStudio {
    func showDiagnostics(fixture: Bool = false) {
        guard let api else { return }
        run({
            try await api.request(fixture ? "api/diagnostics/fixture" : "api/diagnostics",
                                  fixture ? [:] : nil, as: StudioSettings.self)
        }) { [weak self] report in
            self?.presentDiagnostics(report, api: api)
        }
    }

    private func presentDiagnostics(_ report: StudioSettings, api: StudioClient) {
        guard let snapshot = report["snapshot"] else { return }
        let content = vertical(9)
        let description = textLabel("Review the local report before sharing. The bundle contains both views and a blank reproduction form.", wrap: true)
        let scroller = gtk_scrolled_window_new()!
        let label = textLabel(report["summary"]?.text ?? "")
        gtk_label_set_selectable(gtkOpaque(label), 1)
        gtk_widget_set_size_request(scroller, 600, 300)
        gtk_scrolled_window_set_child(gtkOpaque(scroller), label)
        let view = menu([("summary", "Summary"), ("reportJSON", "Complete JSON")], selected: "summary") { key in
            gtk_label_set_text(gtkOpaque(label), report[key]?.text ?? "")
        }
        append(content, description, view, scroller)
        if let checks = report["report"]?.fields?["fixture"]?.fields {
            append(content, textLabel(checks.keys.sorted().map {
                "\($0) · \(checks[$0]?.text ?? "")"
            }.joined(separator: "  ·  "), wrap: true))
        }
        var actions = ["Copy Summary", "Save Bundle…", "Run Built-in Checks"]
        if editable, report["recoveryAvailable"]?.flag == true { actions.append("Reopen Last Project") }
        showDialog(window, title: "Diagnostics", content: content, actions: actions,
                   defaultResponse: GTK_RESPONSE_CANCEL.rawValue) { [weak self] action in
            guard let self else { return }
            if action == 0, let display = gtk_widget_get_display(window), let clipboard = gdk_display_get_clipboard(display) {
                gdk_clipboard_set_text(clipboard, report["summary"]?.text ?? "")
            } else if action == 1 {
                supportPath(title: "Save Diagnostic Bundle", proposed: "Protoke Diagnostics.zip") { [weak self] destination in
                    self?.run({
                        try await api.request("api/diagnostics/save", ["snapshot": snapshot, "path": .string(destination)],
                                              as: StudioSettings.self)
                    }) { [weak self] _ in self?.showError("Diagnostic bundle saved.", isProblem: false) }
                }
            } else if action == 2 { showDiagnostics(fixture: true) }
            else if action == 3 {
                run({
                    try await api.request("api/diagnostics/recover", [:], as: StudioSettings.self)
                }) { [weak self] response in self?.addSongs(response["paths"]?.array?.compactMap(\.text) ?? []) }
            }
        }
    }

    func savePortableProject() { afterDirection { [weak self] in self?.chooseProject() } }

    private func chooseProject() {
        guard let api, var command = trackCommand(), track != nil, !locked, timeline?.readEntries() != false else { return }
        if commitTiming(then: stage) { return showError("The word you were timing is saved. Save the project again to include it.", isProblem: false) }
        // The project keeps the look on screen, drawn or not.
        command.merge(liveCommand()) { _, value in value }
        var embed = true, evidence = false
        let options = vertical(4)
        append(options, toggle("Include copies of the master, artwork and stems", true) { embed = $0 },
               hint(toggle("Include available acoustic analysis evidence", false) { evidence = $0 }, "Adds the saved acoustic timing analysis. It may contain lyrics and timings."))
        supportPath(title: "Save Portable Project", proposed: "Protoke Project", options: options) { [weak self] destination in
            command["destination"] = .string(destination)
            command["referenceMedia"] = .bool(!embed)
            command["includeEvidence"] = .bool(evidence)
            let request = command
            self?.run({ try await api.request("api/studio/project-save", request, as: StudioSettings.self) }) { [weak self] _ in
                self?.showError("Project saved to \(destination)", isProblem: false)
            }
        }
    }

    private func supportPath(title: String, proposed: String, options: Widget? = nil, save: @escaping (String) -> Void) {
        pick(window, title: "Choose the destination folder", folders: true) { [weak self] paths in
            guard let self, let folder = paths.first else { return }
            let name = entry(proposed)
            let content = vertical(8)
            append(content, field("Name", name))
            if let options { append(content, options) }
            showDialog(window, title: title, content: content, actions: ["Save"], defaultResponse: 0) { _ in
                let filename = value(name).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/") else { return }
                save(URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(filename).path)
            }
        }
    }
}
