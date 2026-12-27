import AppKit
import SwiftUI
import ProtokeBackend
import ProtokeCore

/// Media: the songs in the queue and what was found beside each one.
struct QueueList: View {
    @Bindable var studio: StudioModel
    @State private var pasteSong: String?
    @State private var pasted = ""
    @State private var showPaste = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if studio.songs.isEmpty {
                    Text("No songs yet. Use Add in the toolbar, or drop a song, its stems or a project onto the window.")
                        .foregroundStyle(.secondary).padding(16)
                }
                ForEach($studio.songs) { $song in
                    row($song)
                    Divider().padding(.leading, 74)
                }
            }
        }
        .background(StudioStyle.background)
        .sheet(isPresented: $showPaste) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Written lyrics").font(.headline)
                Text("Protoke keeps these words as you write them. The recording only decides when they are sung.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $pasted)
                    .accessibilityLabel("Written lyrics").frame(minHeight: 220)
                HStack {
                    Button("Cancel") { showPaste = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Use Lyrics") {
                        if let index = studio.songs.firstIndex(where: { $0.id == pasteSong }) {
                            studio.songs[index].lyricsText = pasted
                        }
                        showPaste = false
                    }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 460)
        }
    }

    private func row(_ song: Binding<Song>) -> some View {
        let value = song.wrappedValue
        let selected = studio.previewSong?.id == value.id
        return HStack(alignment: .top, spacing: 12) {
            artwork(value.cover ?? studio.cover)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(value.name).font(.headline).lineLimit(1)
                    if let state = studio.songState(value) {
                        Text(state.text).font(.caption).foregroundStyle(state.warning ? Color.orange : Color.secondary)
                    }
                    Spacer()
                    Toggle("Character", isOn: song.face).toggleStyle(.switch).controlSize(.mini)
                        .help("Let Automatic composition include the protogen for this song")
                    Button {
                        let id = value.id
                        studio.songs.removeAll { $0.id == id }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Remove from queue")
                    .accessibilityLabel("Remove \(value.name) from queue")
                }
                HStack(spacing: 18) {
                    asset("Artwork", .cover, song, FilePicker.images, empty: studio.cover == nil ? "Add Artwork…" : "Shared")
                    asset("Lyrics", .lyrics, song, FilePicker.lyrics, empty: value.lyricsText?.isEmpty == false ? "Pasted" : studio.settings["lyricsFile"]?.text == nil ? "Add Lyrics…" : "Shared")
                    if value.stems.isEmpty { asset("Vocal stem", .vocals, song, FilePicker.audio, empty: "Find or separate") }
                    Button(value.lyricsText?.isEmpty != false ? "Paste Lyrics…" : "Edit Lyrics…") {
                        pasteSong = value.id
                        pasted = value.lyricsText ?? ""
                        showPaste = true
                    }
                    .buttonStyle(.link).font(.callout)
                }
                if let choices = value.alternatives, !choices.isEmpty {
                    HStack {
                        Text("Several files match this song:").font(.caption).foregroundStyle(.orange)
                        if let files = choices["cover"] { companionChoice("Artwork", files: files, path: chosen(.cover, song)) }
                        if let files = choices["lyrics"] { companionChoice("Written lyrics", files: files, path: chosen(.lyrics, song)) }
                        if let files = choices["vocals"], value.stems.isEmpty { companionChoice("Isolated vocals", files: files, path: chosen(.vocals, song)) }
                    }
                    .controlSize(.small)
                }
                if !value.stems.isEmpty {
                    HStack(spacing: 6) {
                        Text("Stems").foregroundStyle(.secondary)
                        Text(value.stems.map { ImportPlan.title($0.role) }.formatted(.list(type: .and, width: .narrow))).lineLimit(2)
                            .help(value.stems.map { "\(ImportPlan.title($0.role)): \(filename($0.path))" }.joined(separator: "\n"))
                        Button { song.wrappedValue.stems = []; song.wrappedValue.notes = [] } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Use only the master").accessibilityLabel("Remove stems")
                    }
                    .font(.callout)
                }
                ForEach(value.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                if let issue = studio.fileIssue(value) {
                    Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(selected ? StudioStyle.accent.opacity(0.07) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { studio.previewSongID = value.id }
        .disabled(!studio.canEditFiles || studio.working)
    }

    private func chosen(_ asset: Song.Asset, _ song: Binding<Song>) -> Binding<String?> {
        Binding(get: { song.wrappedValue[asset] }, set: { song.wrappedValue.choose(asset, $0) })
    }

    private func asset(_ title: String, _ asset: Song.Asset, _ song: Binding<Song>, _ extensions: [String], empty: String) -> some View {
        PathControl(title: title, path: chosen(asset, song), extensions: extensions, empty: empty, note: song.wrappedValue.isFound(asset) ? "found" : nil)
    }

    private func companionChoice(_ title: String, files: [String], path: Binding<String?>) -> some View {
        Menu("Choose \(title.lowercased())") {
            ForEach(files, id: \.self) { file in
                Button(URL(fileURLWithPath: file).lastPathComponent) { path.wrappedValue = file }
            }
            Button("Use automatic fallback") { path.wrappedValue = nil }
        }
        .fixedSize()
    }

    private func artwork(_ path: String?) -> some View {
        Group {
            if let path, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").foregroundStyle(StudioStyle.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 48, height: 48)
        .background(StudioStyle.accent.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
    }
}

/// Media inspector: shared inputs, what preparation will do, and the one
/// Prepare action. These are analysis settings; Studio edits never re-run
/// them.
struct MediaInspector: View {
    @Bindable var studio: StudioModel
    @State private var advanced = false

    var body: some View {
        Form {
            if studio.batchID != nil {
                Section {
                    Label(studio.job?.running == true ? "Preparing this queue."
                          : "Prepared. Sync and Studio edits reuse this analysis.",
                          systemImage: studio.job?.running == true ? "hourglass" : "checkmark.seal")
                    if let job = studio.job, !job.running {
                        ForEach(job.review.indices, id: \.self) { index in
                            if let row = job.review[index] {
                                LabeledContent(row.name) {
                                    Text(row.error != nil ? "Needs attention" : (row.remaining ?? 0) > 0
                                         ? "\(row.remaining ?? 0) to review" : "Ready")
                                        .foregroundStyle(row.error != nil ? Color.orange : Color.secondary)
                                }
                            }
                        }
                        if job.review.contains(where: { $0?.state == "failedPrepare" || $0?.state == "queued" }) {
                            Button("Retry Unfinished Preparation") { Task { await studio.retryPreparation() } }
                        }
                    }
                    Button("Edit Queue and Prepare Again…") { Task { await studio.reset(keepSongs: true) } }
                        .disabled(studio.job?.running == true || studio.working)
                        .help("Discards this preparation. Matching transcripts and cached evidence are reused.")
                } header: { Text("Preparation") }
            }
            Section {
                PathControl(title: "Fallback artwork", path: pathBinding("cover"), extensions: FilePicker.images)
                PathControl(title: "Shared lyrics", path: pathBinding("lyricsFile"), extensions: FilePicker.lyrics)
            } header: { Text("Shared files") }
            .disabled(!studio.canEditFiles || studio.working)
            Section {
                LabeledContent("Recognition") {
                    Text(studio.toolStatus("engines", fallback: "No recogniser found · written lyrics only"))
                        .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
                Toggle("Separate vocals when no stem is supplied", isOn: studio.flag("separateVocals"))
                if studio.settings["separateVocals"]?.flag == true {
                    if studio.hasDemucs {
                        Picker("Separation", selection: studio.text("separationQuality", fallback: "fast")) {
                            Text("Fast · Demucs").tag("fast")
                            Text("Smooth · MDX-Net").tag("smooth")
                        }
                    }
                    Text(studio.toolStatus("separators", fallback: "The separation model is not set up. The original mix is used."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if studio.defaults["acousticPilotAvailable"]?.flag == true {
                    Toggle(isOn: $studio.experimentalAcousticPilot) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Experimental acoustic pilot")
                            Text("Sound-group highlighting for qualified 44.1 or 48 kHz English input. Other input keeps the existing timing.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let available = studio.defaults["wordSoundsAvailable"]?.flag {
                    Toggle(isOn: $studio.experimentalWordSounds) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Experimental sound timing")
                            Text(studio.defaults["wordSoundsNeeds"]?.text
                                 ?? "Highlights syllables and sounds inside words where they are heard clearly. Other words are highlighted whole, and word timing stays as it is.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!available)
                }
                DisclosureGroup("Analysis options", isExpanded: $advanced) {
                    Picker("Stem sources", selection: studio.text("stemMode", fallback: "automatic")) {
                        Text("Automatic · supplied stems").tag("automatic")
                        Text("Master only").tag("master")
                        Text("Supplied stems").tag("supplied")
                        Text("Separate vocals and accompaniment").tag("two-stem")
                        if studio.hasDemucs { Text("Separate vocals, drums, bass, other").tag("multi-stem") }
                        else if studio.settings["stemMode"]?.text == "multi-stem" { Text("Vocals, drums, bass, other · Unavailable").tag("multi-stem") }
                    }
                    Picker("Musical analysis", selection: studio.text("acousticQuality", fallback: "standard")) {
                        Text("Standard · 20 ms").tag("standard")
                        Text("Detailed · 10 ms").tag("detailed")
                    }
                    Toggle("Detect tempo automatically", isOn: Binding(
                        get: { (studio.settings["bpm"]?.number ?? 0) == 0 },
                        set: { studio.settings["bpm"] = .number($0 ? 0 : 120) }))
                    if (studio.settings["bpm"]?.number ?? 0) > 0 {
                        Stepper("Tempo · \(Int(studio.settings["bpm"]?.number ?? 120)) BPM",
                                value: studio.integer("bpm", fallback: 120), in: 40...240)
                    }
                    Toggle("Keep the isolated vocal beside the song", isOn: studio.flag("keepVocalStem"))
                    Toggle("Reuse existing word-timed transcripts", isOn: studio.flag("reuseJson"))
                }
            } header: { Text("Analysis") } footer: {
                Text("Prepare recognises and aligns lyrics, then analyses music, stems and artwork. Matching transcripts, stems and cached evidence are reused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!studio.canEditFiles || studio.working)
            if studio.batchID == nil {
                Section {
                    Button {
                        Task { await studio.prepare() }
                    } label: {
                        Label(studio.songs.count > 1 ? "Prepare \(studio.songs.count) Songs" : "Prepare", systemImage: "wand.and.sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!studio.canPrepare)
                    if studio.settings["automationPreset"]?.text != "off" {
                        Button("Prepare Without Recognising Lyrics") { Task { await studio.prepare(recognise: false) } }
                            .disabled(!studio.canPrepare)
                    }
                    if !studio.ffmpeg, let hint = studio.defaults["ffmpegHint"]?.text {
                        Label(hint, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            .font(.caption).textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func pathBinding(_ key: String) -> Binding<String?> {
        Binding(get: { studio.settings[key]?.text }, set: { studio.settings[key] = $0.map { .string($0) } })
    }
}

extension StudioModel {
    /// A per-song state for the queue row once the queue is prepared.
    func songState(_ song: Song) -> (text: String, warning: Bool)? {
        guard let job, let index = songs.firstIndex(where: { $0.id == song.id }),
              job.review.indices.contains(index), let row = job.review[index] else { return nil }
        if row.error != nil { return ("Needs attention", true) }
        switch row.state {
        case "ready": return ((row.remaining ?? 0) > 0 ? "\(row.remaining ?? 0) to review" : "Prepared", false)
        case "queued": return ("Queued", false)
        case "failedPrepare": return ("Preparation failed", true)
        case "failedRender": return ("Export failed", true)
        default: return row.state.map { ($0.capitalized, false) }
        }
    }
}

struct PathControl: View {
    let title: String
    @Binding var path: String?
    var extensions: [String] = []
    var folders = false
    var empty = "Choose…"
    var note: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Button(path.map { filename($0) } ?? empty) {
                if let chosen = FilePicker.choose(extensions, folders: folders).first { path = chosen }
            }
            .lineLimit(1)
            .help(path ?? "Select \(title.lowercased())")
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).help("Found beside the song. Click the name to choose another file.") }
            if path != nil {
                Button { path = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Clear \(title.lowercased())")
            }
        }
        .font(.callout)
    }
}
