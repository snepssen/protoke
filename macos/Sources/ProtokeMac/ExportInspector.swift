import AppKit
import SwiftUI
import ProtokeCore
import ProtokeComposition

/// Export: the output file and how it is rendered. The queue and per-song
/// results are in the pane below the preview; progress and cancellation are
/// in the toolbar activity indicator.
struct ExportInspector: View {
    @Bindable var studio: StudioModel

    var body: some View {
        Form {
            Section {
                Picker("Format", selection: studio.text("format", fallback: "landscape")) {
                    Text("Landscape").tag("landscape")
                    Text("Portrait").tag("portrait")
                }
                .disabled(studio.batchID != nil)
                if let composition = studio.gpuProof?.compositor.composition {
                    LabeledContent("Frame") {
                        Text("\(composition.width) × \(composition.height) · \(frameRate(composition)) fps")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if studio.batchID != nil {
                    Text("Format is part of preparation. Choose it before preparing a queue.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Video") }
            Section {
                Picker("Renderer", selection: studio.text("renderer", fallback: "automatic")) {
                    Text("Automatic").tag("automatic")
                    Text("Native GPU").tag("native")
                    Text("Compatibility (FFmpeg)").tag("compatibility")
                }
                .onChange(of: studio.settings["renderer"]?.text) { _, value in
                    UserDefaults.standard.set(value, forKey: "renderBackend")
                    if studio.isPrepared { Task { await studio.refreshPreview() } }
                }
                Text("Native GPU renders exactly what the preview shows, with every effect. Compatibility is slower: it uses FFmpeg, without the director and with the flat face.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Rendering") }
            Section {
                PathControl(title: "Folder", path: Binding(get: { studio.settings["outputDir"]?.text },
                                                           set: { studio.settings["outputDir"] = $0.map { .string($0) } }),
                            folders: true, empty: "Beside each song")
                    .disabled(studio.job?.running == true)
                if let index = studio.exportIndices.first, let path = studio.outputPath(index) {
                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                }
                if studio.batchID != nil {
                    Text("Existing files are never overwritten without a choice in the queue.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Destination") }
            Section {
                if studio.job?.running == true {
                    Label("Exporting. Progress and Stop are in the toolbar.", systemImage: "film")
                        .foregroundStyle(.secondary)
                } else if !studio.exportIndices.isEmpty {
                    Button {
                        Task { await studio.render() }
                    } label: {
                        Label(studio.exportTitle, systemImage: "film").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(studio.unresolvedConflicts || studio.working)
                    if studio.unresolvedConflicts {
                        Text("Choose what to do with existing files in the queue.").font(.caption).foregroundStyle(.orange)
                    }
                    if studio.exportsAgain { Button("Start a New Queue") { Task { await studio.reset(keepSongs: false) } } }
                } else if studio.job != nil {
                    Button("Start a New Queue") { Task { await studio.reset(keepSongs: false) } }
                } else {
                    Text("Prepare the queue in Media first.").foregroundStyle(.secondary)
                }
                Button("Save Portable Project…") { Task { await studio.savePortableProject() } }
                    .disabled(studio.track == nil || studio.job?.running == true)
                    .help("Save the song, timing, look, direction and seeds as a project that reopens exactly")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func frameRate(_ composition: ProtokeComposition.Composition) -> String {
        let rate = Double(composition.frameRate.numerator) / Double(composition.frameRate.denominator)
        return rate.formatted(.number.precision(.fractionLength(0...2)))
    }
}
