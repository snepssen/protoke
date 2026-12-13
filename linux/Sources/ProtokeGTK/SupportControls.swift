import CGtk
import Foundation
import ProtokeCore

extension LinuxStudio {
    func showDiagnostics(fixture: Bool = false) {
        guard let api else { return }
        withoutPlaybackReset({
            try await api.request(fixture ? "api/diagnostics/fixture" : "api/diagnostics",
                                  fixture ? [:] : nil, as: StudioSettings.self)
        }) { [weak self] report in
            self?.presentDiagnostics(report, api: api)
        }
    }

    private func presentDiagnostics(_ report: StudioSettings, api: StudioAPI) {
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
                    self?.withoutPlaybackReset({
                        try await api.request("api/diagnostics/save", ["snapshot": snapshot, "path": .string(destination)],
                                              as: StudioSettings.self)
                    }) { [weak self] _ in self?.showError("Diagnostic bundle saved.") }
                }
            } else if action == 2 { showDiagnostics(fixture: true) }
            else if action == 3 {
                withoutPlaybackReset({
                    try await api.request("api/diagnostics/recover", [:], as: StudioSettings.self)
                }) { [weak self] response in self?.addAudio(response["paths"]?.array?.compactMap(\.text) ?? []) }
            }
        }
    }

    func savePortableProject() {
        guard let api, let jobID, track != nil else { return }
        let index = trackIndex
        supportPath(title: "Save Portable Project", proposed: "Protoke Project") { [weak self] destination in
            self?.withoutPlaybackReset({
                try await api.request("api/studio/project-save",
                    ["jobId": .string(jobID), "track": .number(Double(index)), "destination": .string(destination)],
                    as: StudioSettings.self)
            }) { [weak self] _ in self?.showError("Portable project saved. Use Add Folder to reopen it.") }
        }
    }

    private func supportPath(title: String, proposed: String, save: @escaping (String) -> Void) {
        pick(window, title: "Choose the destination folder", folders: true) { [weak self] paths in
            guard let self, let folder = paths.first else { return }
            let name = entry(proposed)
            showDialog(window, title: title, content: field("Name", name), actions: ["Save"], defaultResponse: 0) { _ in
                let filename = value(name).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/") else { return }
                save(URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(filename).path)
            }
        }
    }
}
