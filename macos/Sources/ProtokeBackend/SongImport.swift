import Foundation
import ProtokeCore
import ProtokeProject

/// Turns what somebody chose or dropped into songs: audio files, folders of them, and saved projects.
/// Remembers which project owns an audio file that lies elsewhere.
public struct SongImport: Sendable {
    public enum Found: Sendable {
        case songs([Song])
        /// The first project that cannot open before these files are pointed out.
        case missing(URL, [ProjectRelink.Missing])
    }

    static let audio: Set<String> = ["wav", "mp3", "m4a", "flac", "aiff", "aif", "ogg"]
    private var projects: [String: URL] = [:]

    public init() {}

    public mutating func open(_ paths: [String]) throws -> Found {
        var known = projects, files: [String] = []
        for path in paths {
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
                if Self.audio.contains((path as NSString).pathExtension.lowercased()) { files.append(path) }
                continue
            }
            let (found, project) = try TrackDiscovery.scanFolder(path)
            if let project, let master = found.first {
                known[ProjectManifest.realPath(master)] = project
                Locations.rememberProject(project)
            }
            files += found
        }
        guard !files.isEmpty else { throw StudioAPI.Failure.request("No supported audio files.") }
        let songs = try files.map { try Song(TrackDiscovery.assets(for: $0, imports: known)) }
        projects = known
        return .songs(songs)
    }
}
