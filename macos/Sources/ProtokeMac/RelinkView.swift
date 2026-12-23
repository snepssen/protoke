import ProtokeProject
import SwiftUI

/// A project whose files have moved: each one, and a way to point it out.
struct RelinkView: View {
    @Bindable var studio: StudioModel
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Locate Missing Files").font(.title2.bold())
            Text("Some files of “\(studio.relinking?.manifest.deletingLastPathComponent().lastPathComponent ?? "")” have moved or changed. Show Protoke where one is now, and it looks for the others beside it. Only the original files are accepted.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(studio.relinking?.missing ?? []) { file in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.title)
                        Text(file.isChanged ? "\(file.name) has changed" : file.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Locate…") { locate(file) }.accessibilityLabel("Locate \(file.title)").disabled(busy)
                }
            }
            if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { studio.sheet = nil; studio.relinking = nil }.keyboardShortcut(.cancelAction).disabled(busy)
            }
        }
        .padding(24).frame(width: 480)
    }

    private func locate(_ file: ProjectRelink.Missing) {
        let type = (file.name as NSString).pathExtension.lowercased()
        guard let chosen = FilePicker.choose([type]).first else { return }
        busy = true
        error = nil
        Task {
            do { try await studio.locate(file.id, at: chosen) } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
