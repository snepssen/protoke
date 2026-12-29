import ProtokeBackend
import ProtokeCore
import ProtokeProject
import SwiftUI

/// Files on their way to becoming songs.
struct ImportDraft {
    var mode = ImportPlan.Mode.single
    var source = ImportPlan.Source.master
    var paths: [String] = []
    var plan: ImportPlan?
}

/// Add Song / Stems: how many songs, from what kind of audio, and what each file is.
struct ImportView: View {
    @Bindable var studio: StudioModel
    @State private var error: String?
    @State private var busy = false

    private var draft: ImportDraft { studio.importing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Song / Stems").font(.title2.bold())
            HStack(spacing: 28) {
                Picker("Processing", selection: choice(\.mode)) {
                    Text("Single song").tag(ImportPlan.Mode.single)
                    Text("Batch").tag(ImportPlan.Mode.batch)
                }
                Picker("Audio", selection: choice(\.source)) {
                    Text("Master").tag(ImportPlan.Source.master)
                    Text("My own stems").tag(ImportPlan.Source.stems)
                }
            }
            .pickerStyle(.segmented).fixedSize().disabled(busy)
            Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(draft.plan == nil ? "Choose Files…" : "Add Files…") { add(FilePicker.choose(FilePicker.audio, multiple: true)) }
                if draft.mode == .batch || draft.source == .stems {
                    Button(draft.plan == nil ? "Choose Folder…" : "Add Folder…") { add(FilePicker.choose(folders: true)) }
                }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            if let plan = draft.plan {
                if let question = plan.question { ask(question, plan) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(plan.songs, id: \.self) { song($0, plan) }
                        let left = plan.files.filter { $0.role == "none" && !plan.songs.contains($0.song) }
                        if !left.isEmpty { VStack(alignment: .leading, spacing: 6) { Text("Left out").font(.headline); ForEach(left) { row($0, plan) } } }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(minHeight: 120, maxHeight: 340)
                .background(StudioStyle.background, in: RoundedRectangle(cornerRadius: 8))
                ForEach(plan.problems, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange) }
            }
            if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(draft.plan.map { $0.songs.count > 1 ? "Add \($0.songs.count) Songs" : "Add Song" } ?? "Add Song") { finish() }
                    .keyboardShortcut(.defaultAction).disabled(busy || draft.plan?.canImport != true)
            }
        }
        .padding(24).frame(width: 640)
        .task { if draft.plan == nil, !draft.paths.isEmpty { replan() } }
    }

    private var explanation: String {
        switch (draft.mode, draft.source) {
        case (.single, .master): "One finished recording."
        case (.single, .stems): "All files belong to one song. Add its master as well if you have it. Otherwise Protoke mixes the stems."
        case (.batch, .master): "Every file is a song of its own."
        case (.batch, .stems): "Files are grouped into songs by their names and folders. Check the groups before adding them."
        }
    }

    @ViewBuilder private func ask(_ question: ImportPlan.Question, _ plan: ImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question == .stems ? "Some of these files look like stems of the same song." : "Do these files belong to one song?").font(.headline)
            HStack {
                Button(question == .stems ? "Group Them as Stems" : "Yes, They Are Its Stems") { answer(true) }
                Button(question == .stems ? "Each Is a Song" : "No, Add \(plan.songs.count) Songs") { answer(false) }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func song(_ name: String, _ plan: ImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline)
            ForEach(plan.files(of: name)) { row($0, plan) }
            ForEach(plan.notes(name), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func row(_ file: ImportPlan.File, _ plan: ImportPlan) -> some View {
        HStack(spacing: 10) {
            Text(file.name).lineLimit(1).truncationMode(.middle).help(file.path)
            if file.isFound { Text("Found beside the stems").font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            if let seconds = file.seconds { Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
            if plan.source == .stems {
                Picker("Role of \(file.name)", selection: Binding(get: { file.role }, set: { studio.importing.plan?.assign(file.path, role: $0) })) {
                    if file.role.isEmpty { Text("Choose…").tag("") }
                    ForEach(ImportPlan.roles, id: \.id) { Text($0.title).tag($0.id) }
                }
                .labelsHidden().frame(width: 150)
                if plan.mode == .batch, plan.songs.count > 1 {
                    Picker("Song of \(file.name)", selection: Binding(get: { file.song }, set: { studio.importing.plan?.move(file.path, to: $0) })) {
                        ForEach(plan.songs.contains(file.song) ? plan.songs : plan.songs + [file.song], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 130)
                }
            }
        }
        .controlSize(.small)
        .disabled(busy || plan.question != nil)
    }

    // MARK: Work

    private func choice<Value>(_ key: WritableKeyPath<ImportDraft, Value>) -> Binding<Value> {
        Binding(get: { studio.importing[keyPath: key] }, set: { studio.importing[keyPath: key] = $0; if !draft.paths.isEmpty { replan() } })
    }

    private func work(_ operation: @escaping (StudioClient) async throws -> Void) {
        guard let api = studio.api, !busy else { return }
        busy = true
        error = nil
        Task {
            do { try await operation(api) } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    private func accept(_ plan: ImportPlan) { (studio.importing.plan, studio.importing.mode, studio.importing.source) = (plan, plan.mode, plan.source) }

    private func replan() {
        let draft = draft
        work { api in accept(try await api.importPlan(draft.paths, mode: draft.mode, source: draft.source)) }
    }

    private func add(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        studio.importing.paths += paths
        guard let plan = draft.plan else { return replan() }
        work { api in accept(try await api.importPlan(plan, adding: paths)) }
    }

    private func answer(_ together: Bool) {
        guard let plan = draft.plan else { return }
        work { api in accept(try await api.importPlan(plan, together: together)) }
    }

    private func finish() {
        guard let plan = draft.plan else { return }
        work { api in
            studio.add(try await api.importSongs(plan))
            studio.sheet = nil
        }
    }
}
