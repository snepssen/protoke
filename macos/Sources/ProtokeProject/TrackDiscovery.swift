import Foundation

/// Companion artwork, lyric and vocal discovery for one audio track: the
/// native form of `track_assets.py` plus the studio's `/api/assets` and
/// folder-scan routes. A file is matched only when the choice is unambiguous;
/// otherwise every candidate is offered as an alternative.
public enum TrackDiscovery {
    public static let audioExtensions = [".wav", ".mp3", ".m4a", ".flac", ".aiff", ".aif", ".ogg"]
    public static let imageExtensions = [".png", ".jpg", ".jpeg", ".webp", ".tif", ".tiff"]
    public static let lyricExtensions = [".md", ".txt", ".rtf"]
    /// How stem separators name the vocal they extract: UVR5 writes `<track>_(Vocals).wav`.
    public static let vocalMarkers = ["vocals", "vocal", "vox"]

    public struct Companions: Equatable, Sendable {
        public var audio: String
        public var cover: String?
        public var lyrics: String?
        public var vocals: String?
        public var alternatives: [String: [String]]
        /// Set when a saved project owns this audio.
        public var direction: String?
        public var project: String?
        public var face: Bool?
        public var lyricsText: String?

        /// One item of the service's `/api/assets`.
        public var json: OrderedJSON {
            func optional(_ value: String?) -> OrderedJSON { value.map(OrderedJSON.string) ?? .null }
            var fields: [(String, OrderedJSON)] = [
                ("audio", .string(audio)), ("cover", optional(cover)), ("lyrics", optional(lyrics)), ("vocals", optional(vocals)),
                ("alternatives", .object(["cover", "lyrics", "vocals"].compactMap { key in
                    alternatives[key].map { (key, .array($0.map(OrderedJSON.string))) }
                })),
            ]
            if let direction { fields.append(("direction", .string(direction))) }
            if let face { fields.append(("face", .bool(face))) }
            if let lyricsText { fields.append(("lyricsText", .string(lyricsText))) }
            if let project { fields.append(("project", .string(project))) }
            return .object(fields)
        }
    }

    /// A punctuation- and case-insensitive filename stem.
    public static func canonicalStem(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let stem = PythonText.casefold(PythonText.nfkc(PythonText.splitExtension(name).stem))
        return String(String.UnicodeScalarView(stem.unicodeScalars.filter(PythonText.isWord)))
    }

    package static func hasExtension(_ name: String, _ extensions: [String]) -> Bool {
        let lower = name.lowercased()
        return extensions.contains { lower.hasSuffix($0) }
    }

    /// Directory entries sorted as `sorted(os.listdir(folder), key=str.casefold)`.
    package static func sortedEntries(_ folder: String) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.isEmpty ? "." : folder) else { return [] }
        return names.map { (PythonText.casefold($0), $0) }
            .enumerated()
            .sorted { $0.element.0 == $1.element.0 ? $0.offset < $1.offset : $0.element.0.unicodeScalars.lexicographicallyPrecedes($1.element.0.unicodeScalars) }
            .map(\.element.1)
    }

    package static func isFile(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
    }

    package static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : (folder.hasSuffix("/") ? folder + name : folder + "/" + name)
    }

    /// Exact basename matches first; otherwise every canonical match.
    public static func companionCandidates(_ audio: String, _ extensions: [String]) -> [String] {
        let wanted = canonicalStem(audio)
        let exact = PythonText.casefold(PythonText.splitExtension((audio as NSString).lastPathComponent).stem)
        let folder = (audio as NSString).deletingLastPathComponent
        var matched: [String] = [], strict: [String] = []
        for name in sortedEntries(folder) {
            let path = join(folder, name)
            guard isFile(path), hasExtension(name, extensions), canonicalStem(path) == wanted else { continue }
            matched.append(path)
            if PythonText.casefold(PythonText.splitExtension(name).stem) == exact { strict.append(path) }
        }
        return strict.isEmpty ? matched : strict
    }

    /// Artwork and lyrics named after a song in another folder: the only match, or all of several.
    public static func companions(named name: String, in folder: String) -> (cover: (String?, [String]?), lyrics: (String?, [String]?)) {
        func only(_ extensions: [String]) -> (String?, [String]?) {
            let paths = companionCandidates(join(folder, name), extensions)
            return paths.count == 1 ? (paths[0], nil) : (nil, paths.isEmpty ? nil : paths)
        }
        return (only(imageExtensions), only(lyricExtensions))
    }

    /// A sibling vocal-only render of this track, if separation was already done.
    public static func vocalCandidates(_ audio: String) -> [String] {
        func flat(_ path: String) -> String { canonicalStem(path).replacingOccurrences(of: "_", with: "") }
        let wanted = flat(audio)
        let folder = (audio as NSString).deletingLastPathComponent
        var matched: [String] = []
        for name in sortedEntries(folder) {
            let path = join(folder, name)
            guard isFile(path), hasExtension(name, audioExtensions) else { continue }
            let stem = flat(path)
            if stem == wanted { continue }
            for marker in vocalMarkers where stem.hasSuffix(marker) {
                let body = String(stem.dropLast(marker.count))
                // Only a track number may sit in front of the song's name.
                if body == wanted || body.hasSuffix(wanted) && PythonText.isDigits(body.dropLast(wanted.count)) {
                    matched.append(path)
                    break
                }
            }
        }
        return matched
    }

    /// `track_assets.resolve_track_assets`.
    public static func resolve(_ audio: String) -> Companions {
        let candidates = [("cover", companionCandidates(audio, imageExtensions)),
                          ("lyrics", companionCandidates(audio, lyricExtensions)),
                          ("vocals", vocalCandidates(audio))]
        var result = Companions(audio: audio, alternatives: [:])
        for (key, paths) in candidates {
            let single = paths.count == 1 ? paths[0] : nil
            switch key {
            case "cover": result.cover = single
            case "lyrics": result.lyrics = single
            default: result.vocals = single
            }
            if paths.count > 1 { result.alternatives[key] = paths }
        }
        return result
    }

    /// Supported audio below a folder, in the order `os.walk` visits it.
    public static func scanAudioTree(_ folder: String) -> [String] {
        var found: [String] = []
        func walk(_ current: String) {
            var directories: [String] = []
            for name in sortedEntries(current) {
                let path = join(current, name)
                var isDirectory: ObjCBool = false
                // os.walk follows a symlinked folder into its name list but never descends into it.
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                    if !name.hasPrefix("."), (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil {
                        directories.append(path)
                    }
                    continue
                }
                if !name.hasPrefix("."), hasExtension(name, audioExtensions) { found.append(path) }
            }
            directories.forEach(walk)
        }
        walk(folder)
        return found
    }

    /// A chosen folder: a saved project's master, or every supported audio file below it.
    public static func scanFolder(_ folder: String) throws -> (paths: [String], project: URL?) {
        let manifest = URL(fileURLWithPath: folder).appendingPathComponent(ProjectManifest.fileName)
        if isFile(manifest.path) {
            let opened = try ProjectManifest.openTrack(manifest)
            return ([opened.assets["master"]!], manifest)
        }
        return (scanAudioTree(folder), nil)
    }

    /// The studio's `/api/assets` answer for one audio file. `imports` maps a
    /// master's real path to a project imported from elsewhere (a referenced project).
    public static func assets(for audio: String, imports: [String: URL] = [:]) throws -> Companions {
        var result = resolve(audio)
        guard isFile(audio) else { return result }
        let real = ProjectManifest.realPath(audio)
        let nearby = URL(fileURLWithPath: (audio as NSString).deletingLastPathComponent).appendingPathComponent(ProjectManifest.fileName)
        if let manifest = imports[real] ?? (isFile(nearby.path) ? nearby : nil) {
            let opened = try ProjectManifest.openTrack(manifest)
            if let master = opened.assets["master"], ProjectManifest.realPath(master) == real {
                result.cover = opened.assets["cover"] ?? result.cover
                result.lyrics = opened.assets["lyrics"] ?? result.lyrics
                result.vocals = opened.assets["vocals"] ?? result.vocals
                result.direction = opened.assets["direction"]
                result.face = opened.settings["face"]?.truthy ?? false
                result.project = manifest.path
            }
        }
        // Pasted lyrics are kept beside the audio and apply only to the same recording.
        let paste = URL(fileURLWithPath: audio).deletingPathExtension().appendingPathExtension("written-lyrics.json")
        if let data = try? Data(contentsOf: paste), let saved = try? OrderedJSON.parse(data),
           let text = saved["text"]?.text, !text.isEmpty,
           let identity = saved["audioSHA256"]?.text, identity == (try? FileIdentity.sha256(of: URL(fileURLWithPath: real))) {
            result.lyricsText = text
        }
        return result
    }
}
