import Foundation
import ProtokeCore
import ProtokeProject
import ProtokeStudio

/// Turns what somebody chose or dropped into songs: audio files, folders of them, and saved projects.
/// Remembers which project owns an audio file that lies elsewhere.
public struct SongImport: Sendable {
    public enum Found: Sendable {
        case songs([Song])
        /// The first project that cannot open before these files are pointed out.
        case missing(URL, [ProjectRelink.Missing])
        /// Files that could be songs or stems. Somebody has to say which, in the import window. Projects among them are open.
        case unclear([String], opened: [Song])
    }

    static let audio: Set<String> = ["wav", "mp3", "m4a", "flac", "aiff", "aif", "ogg"]
    private var projects: [String: URL] = [:]

    public init() {}

    public mutating func open(_ paths: [String]) throws -> Found {
        var known = projects, files: [String] = [], loose: [String] = []
        for path in paths {
            // A project is its folder, whichever of the two was chosen.
            let path = (path as NSString).lastPathComponent == ProjectManifest.fileName ? (path as NSString).deletingLastPathComponent : path
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else {
                throw StudioAPI.Failure.request("No such file or folder: \(path)")
            }
            let folder = isFolder.boolValue ? path : (path as NSString).deletingLastPathComponent
            let manifest = known[ProjectManifest.realPath(path)] ?? URL(fileURLWithPath: folder).appendingPathComponent(ProjectManifest.fileName)
            if FileManager.default.fileExists(atPath: manifest.path) {
                let missing = try ProjectRelink.missing(in: manifest)
                if !missing.isEmpty { return .missing(manifest, missing) }
            }
            guard isFolder.boolValue else {
                if Self.audio.contains((path as NSString).pathExtension.lowercased()) {
                    if FileManager.default.fileExists(atPath: manifest.path) { files.append(path) } else { loose.append(path) }
                }
                continue
            }
            guard FileManager.default.fileExists(atPath: manifest.path) else {
                let inside = try TrackDiscovery.scanFolder(path).0
                loose += inside.count == 1 ? inside : [path]
                continue
            }
            let (found, project) = try TrackDiscovery.scanFolder(path)
            if let project, let master = found.first {
                known[ProjectManifest.realPath(master)] = project
                Locations.rememberProject(project)
            }
            files += found
        }
        // One recording is one song. Anything else is asked about.
        let isUnclear = loose.count > 1 || loose.contains { !Self.audio.contains(($0 as NSString).pathExtension.lowercased()) }
        if !isUnclear { files += loose }
        guard !files.isEmpty || isUnclear else { throw StudioAPI.Failure.request("No supported audio files.") }
        let songs = try files.map { try Song(TrackDiscovery.assets(for: $0, imports: known)) }
        projects = known
        return isUnclear ? .unclear(loose, opened: songs) : .songs(songs)
    }
}

/// The windows know it under this name without the rest of the studio.
public typealias ImportPlan = ProtokeStudio.ImportPlan

/// Choosing what files are before they become songs. The rules are `ImportPlan`'s, so every window asks the same questions.
extension StudioClient {
    private func tools() async throws -> StudioContext {
        guard let native = native as? NativeBackend else { throw StudioAPI.Failure.request("Importing is not available here.") }
        return await native.importTools()
    }
    public func importPlan(_ paths: [String], mode: ImportPlan.Mode, source: ImportPlan.Source) async throws -> ImportPlan {
        try await tools().importPlan(paths, mode: mode, source: source)
    }
    public func importPlan(_ plan: ImportPlan, adding paths: [String]) async throws -> ImportPlan { try await tools().importPlan(plan, adding: paths) }
    public func importPlan(_ plan: ImportPlan, together: Bool) async throws -> ImportPlan { try await tools().importPlan(plan, together: together) }

    /// Songs with their stems lined up, and the artwork and lyrics that lie beside the song or its stems.
    public func importSongs(_ plan: ImportPlan) async throws -> [Song] {
        try await tools().importedSongs(plan).map { made in
            var found = try TrackDiscovery.assets(for: made.audio)
            let name = (made.audio as NSString).lastPathComponent
            for folder in made.folders {
                let there = TrackDiscovery.companions(named: name, in: folder)
                if found.cover == nil, found.alternatives["cover"] == nil { (found.cover, found.alternatives["cover"]) = there.cover }
                if found.lyrics == nil, found.alternatives["lyrics"] == nil { (found.lyrics, found.alternatives["lyrics"]) = there.lyrics }
            }
            if !made.stems.isEmpty { (found.vocals, found.alternatives["vocals"]) = (made.vocals, nil) }
            var song = Song(found)
            song.stems = made.stems.map { Song.Stem(id: $0.id, role: $0.role, path: $0.path, offsetUs: $0.offset, checked: $0.isAligned) }
            song.notes = made.notes
            return song
        }
    }
}
