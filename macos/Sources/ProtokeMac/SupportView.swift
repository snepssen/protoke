import AppKit
import SwiftUI
import ProtokeCore
import UniformTypeIdentifiers

struct SupportView: View {
    @Bindable var studio: StudioModel
    @State private var document: StudioSettings = [:]
    @State private var error: String?
    @State private var busy = false
    @State private var showJSON = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Diagnostics").font(.title2.bold())
                Spacer()
                Button("Done") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
            }
            Text("Review the local report before sharing. The bundle contains this summary, the JSON report and a blank reproduction form.")
                .foregroundStyle(.secondary)
            Picker("Report", selection: $showJSON) {
                Text("Summary").tag(false)
                Text("Complete JSON").tag(true)
            }
            .pickerStyle(.segmented)
            ScrollView {
                Text(document[showJSON ? "reportJSON" : "summary"]?.text ?? "Preparing diagnostics…")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if document["recoveryAvailable"]?.flag == true {
                Button("Reopen Last Project") { Task { await reopen() } }.disabled(!studio.canEditFiles || busy)
            }
            if let error { Text(error).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                Button("Copy Summary") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(document["summary"]?.text ?? "", forType: .string)
                }.disabled(document["snapshot"] == nil)
                Button("Run Built-in Checks") { Task { await load(fixture: true) } }
                Spacer()
                Button("Save Bundle…", action: save).disabled(document["snapshot"] == nil)
            }.disabled(busy)
        }
        .padding(22)
        .frame(minWidth: 620, minHeight: 470)
        .task { await load() }
    }

    private func load(fixture: Bool = false) async {
        guard let api = studio.api else { return }
        busy = true
        defer { busy = false }
        do {
            document = fixture ? try await api.request("api/diagnostics/fixture", [:]) : try await api.request("api/diagnostics")
            if let stages = document["report"]?.fields?["fixture"]?.fields {
                error = stages.keys.sorted().map { key in "\(key) · \(stages[key]?.text ?? "")" }.joined(separator: "\n")
            } else { error = nil }
        } catch { self.error = error.localizedDescription }
    }

    private func reopen() async {
        guard let api = studio.api else { return }
        do {
            let response: StudioSettings = try await api.request("api/diagnostics/recover", [:])
            await studio.addSongs(response["paths"]?.array?.compactMap(\.text) ?? [])
            studio.sheet = nil
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        guard let api = studio.api, let snapshot = document["snapshot"] else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "Protoke Diagnostics.zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            busy = true
            defer { busy = false }
            do {
                let _: StudioSettings = try await api.request("api/diagnostics/save",
                    ["snapshot": snapshot, "path": .string(url.path)])
                error = "Diagnostic bundle saved."
            } catch { self.error = error.localizedDescription }
        }
    }
}

extension StudioModel {
    func savePortableProject() async {
        guard let api, let batchID, track != nil else { return }
        let panel = NSSavePanel()
        panel.title = "Save Portable Project"
        panel.nameFieldStringValue = "Protoke Project"
        panel.canCreateDirectories = true
        let embed = NSButton(checkboxWithTitle: "Include copies of the master, artwork and stems", target: nil, action: nil)
        embed.state = .on
        let acoustic = NSButton(checkboxWithTitle: "Include available acoustic analysis evidence", target: nil, action: nil)
        acoustic.toolTip = "Adds the saved acoustic timing analysis. It may contain lyrics and timings."
        let options = NSStackView(views: [embed, acoustic])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 6
        options.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        panel.accessoryView = options
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await settleDirection()
        do {
            let command: StudioSettings = ["jobId": .string(batchID), "track": .number(Double(trackIndex)), "destination": .string(url.path),
                                           "referenceMedia": .bool(embed.state != .on), "includeEvidence": .bool(acoustic.state == .on)]
            let _: StudioSettings = try await api.request("api/studio/project-save", command.merging(liveCommand()) { value, _ in value })
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { alert = error.localizedDescription }
    }
}
