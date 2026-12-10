import AppKit
import SwiftUI

struct FilesView: View {
    @Bindable var studio: StudioModel
    @State private var dropping = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeading(title: "Build your queue", subtitle: "Choose the audio, artwork and lyrics for each song.")
                HStack {
                    Button("Add Audio…", systemImage: "plus") {
                        let paths = FilePicker.choose(FilePicker.audio, multiple: true)
                        Task { await studio.addSongs(paths) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!studio.canEditFiles)
                    Button("Add Folder…", systemImage: "folder.badge.plus") {
                        if let path = FilePicker.choose(folders: true).first {
                            Task { await studio.addFolder(path) }
                        }
                    }
                    .disabled(!studio.canEditFiles)
                    if !studio.canEditFiles {
                        Spacer()
                        Button("Edit Queue…") {
                            Task { await studio.reset(keepSongs: true); studio.changeStep(.files) }
                        }
                    }
                }
                .disabled(studio.working && studio.canEditFiles)

                .disabled(!studio.canEditFiles && studio.working)

                if studio.songs.isEmpty {
                    StudioCard(title: "") {
                        ContentUnavailableView("Drop audio or a folder here", systemImage: "square.and.arrow.down",
                                               description: Text("Protoke finds matching artwork and lyrics beside your songs."))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 155)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 11)
                            .strokeBorder(StudioStyle.accent.opacity(dropping ? 1 : 0.4), style: StrokeStyle(dash: [6, 4]))
                            .allowsHitTesting(false)
                    }
                } else {
                    if studio.fileIssueCount > 0 {
                        Label("\(studio.fileIssueCount) \(studio.fileIssueCount == 1 ? "song needs" : "songs need") attention before processing",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    StudioCard(title: "Songs") {
                        ForEach($studio.songs) { $song in
                            VStack(spacing: 10) {
                                HStack(alignment: .center, spacing: 12) {
                                    artwork(song.cover ?? studio.cover)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(song.name).font(.headline).lineLimit(1)
                                        Text(filename(song.audio)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        if song.vocals != nil {
                                            Label("Vocal stem found", systemImage: "mic").font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Toggle("Face", isOn: $song.face).toggleStyle(.switch).controlSize(.small)
                                    Button {
                                        let id = song.id
                                        studio.songs.removeAll { $0.id == id }
                                    } label: { Image(systemName: "trash") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                    .help("Remove from queue")
                                    .accessibilityLabel("Remove \(song.name) from queue")
                                }
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 24) {
                                        PathControl(title: "Artwork", path: $song.cover, extensions: FilePicker.images,
                                                    empty: studio.cover == nil ? "Required…" : "Using shared artwork")
                                        PathControl(title: "Lyrics", path: $song.lyrics, extensions: FilePicker.lyrics,
                                                    empty: studio.settings["lyricsFile"]?.text == nil ? "Will be transcribed" : "Check shared lyrics")
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    VStack(alignment: .leading, spacing: 7) {
                                        PathControl(title: "Artwork", path: $song.cover, extensions: FilePicker.images,
                                                    empty: studio.cover == nil ? "Required…" : "Using shared artwork")
                                        PathControl(title: "Lyrics", path: $song.lyrics, extensions: FilePicker.lyrics,
                                                    empty: studio.settings["lyricsFile"]?.text == nil ? "Will be transcribed" : "Check shared lyrics")
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if let issue = studio.fileIssue(song) {
                                    Label(issue, systemImage: "exclamationmark.circle").font(.caption)
                                        .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .disabled(!studio.canEditFiles || studio.working)
                            if song.id != studio.songs.last?.id { Divider() }
                        }
                    }
                }
                StudioCard(title: "Shared files") {
                    PathControl(title: "Fallback artwork", path: pathBinding("cover"), extensions: FilePicker.images)
                    PathControl(title: "Shared lyrics", path: pathBinding("lyricsFile"), extensions: FilePicker.lyrics)
                    PathControl(title: "Export folder", path: pathBinding("outputDir"), folders: true, empty: "Beside each song")
                }
                .disabled(!studio.canEditFiles || studio.working)
            }
            .padding(24)
            .contentShape(Rectangle())
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard studio.canEditFiles, !studio.working else { return false }
            Task {
                var files: [String] = []
                for provider in providers {
                    let path: String? = await withCheckedContinuation { continuation in
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            continuation.resume(returning: url?.resolvingSymlinksInPath().path)
                        }
                    }
                    if let path { files.append(path) }
                }
                await studio.addDropped(files)
            }
            return true
        }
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

    private func pathBinding(_ key: String) -> Binding<String?> {
        Binding(get: { studio.settings[key]?.text }, set: { studio.settings[key] = $0.map { .string($0) } })
    }
}

struct PathControl: View {
    let title: String
    @Binding var path: String?
    var extensions: [String] = []
    var folders = false
    var empty = "Choose…"

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Button(path.map { filename($0) } ?? empty) {
                if let chosen = FilePicker.choose(extensions, folders: folders).first { path = chosen }
            }
            .lineLimit(1)
            .help(path ?? "Select \(title.lowercased())")
            if path != nil {
                Button { path = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Clear \(title.lowercased())")
            }
        }
        .font(.callout)
    }
}
