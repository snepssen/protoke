import Foundation

/// A prepared song's document (docs/prepared-song.md): everything preparation
/// found, as `Song.json` with its long number lists in `Arrays.bin`. The Python
/// reference is `prepared_song.py`.
public enum PreparedSong {
    public static let schema = "protoke.prepared-song/1"
    public static let document = "Song.json", arrays = "Arrays.bin"
    /// The document's folder in a project, and its asset name in the manifest.
    public static let folder = "Prepared", asset = "prepared"
    /// The acoustic pilot's own answer, beside the document.
    package static let ownership = "native-ownership.json"
    typealias Failure = ProjectManifest.Failure

    /// Hand timing that belongs to the document's timelines.
    static let drafts = ["written", "performance", "observation"]
    /// What a project owns elsewhere, or what is made again from its files.
    static let notInProjects: Set<String> = ["mix", "preparedArtwork", "voicePreview", "acousticReport", "outputFolder", "output"]

    /// Writes the document at `path` as part of a project, into the new `folder`, and
    /// answers its checksum. `assets` names the project's files by their real paths.
    static func embed(_ path: String, into folder: String, assets: [String: String]) throws -> String {
        let source = (ProjectManifest.realPath(path) as NSString).deletingLastPathComponent
        guard let song = OrderedJSON.python(try Data(contentsOf: URL(fileURLWithPath: path))), song["schema"]?.text == schema,
              let media = song["media"]?.fields, let timing = song["timing"]?.fields, let numbers = song["arrays"]?.text,
              let master = song["media"]?["master"].flatMap(target) else { throw Failure("The prepared song is incomplete.") }
        try ExactFiles.makeFolder(folder)
        var bundle = Bundle(source: source, folder: folder, assets: assets)
        try bundle.add(TrackDiscovery.join(source, numbers), arrays)

        let name = (master as NSString).lastPathComponent, stem = String(name.dropLast(PythonText.suffix(name).count))
        let hasDrafts = drafts.contains { song["timing"]?[$0]?.truthy == true }
        let neutral = song["media"]?["neutralCover"]?.flag == true
        let keptMedia = media.map { key, value in
            (key, notInProjects.contains(key) || key == "transcript" && hasDrafts || key == "cover" && neutral ? OrderedJSON.null : value)
        }
        let keptTiming = try timing.map { key, value -> (String, OrderedJSON) in
            guard value.truthy else { return (key, value) }
            if drafts.contains(key) {
                guard let edits = value["edits"].flatMap(target).map({ ($0 as NSString).lastPathComponent }), edits.hasPrefix(stem) else {
                    throw Failure("The song's hand timing has another name than the song.")
                }
                return (key, value.replacing("edits", .string(String(edits.dropFirst(stem.count)))))
            }
            return (key, key == "saved" && value["report"] != nil ? value.replacing("report", .null) : value)
        }
        var fields: [(String, OrderedJSON)] = []
        for (key, value) in song.fields! where key != "files" {
            switch key {
            case "arrays": fields.append((key, .string(arrays)))
            case "settings": fields.append((key, .null))
            case "media": fields.append((key, try bundle.value(.object(keptMedia))))
            case "timing": fields.append((key, try bundle.value(.object(keptTiming))))
            case "direction": fields.append((key, try bundle.value(value.replacing("saved", .null))))
            default: fields.append((key, try bundle.value(value)))
            }
        }
        let data = OrderedJSON.object(fields + [("files", .object(bundle.files))]).serialized()
        try writeAtomically(data, toPath: TrackDiscovery.join(folder, document))
        return FileIdentity.sha256(of: data)
    }

    static func target(_ value: OrderedJSON) -> String? { value["$path"]?.text ?? value["$file"]?.text }

    private struct Bundle {
        let source: String, folder: String, assets: [String: String]
        var files: [(String, OrderedJSON)] = []
        var copied: [String: String] = [:]

        init(source: String, folder: String, assets: [String: String]) { self.source = source; self.folder = folder; self.assets = assets }

        mutating func add(_ origin: String, _ name: String) throws {
            let target = TrackDiscovery.join(folder, name)
            try ProjectWriter.copyContents(origin, target)
            let url = URL(fileURLWithPath: target)
            let size = try FileManager.default.attributesOfItem(atPath: target)[.size] as? Int ?? 0
            files.append((name, .object([("sha256", .string(try FileIdentity.sha256(of: url))), ("bytes", .integer(size))])))
        }

        mutating func value(_ item: OrderedJSON) throws -> OrderedJSON {
            switch item {
            case .array(let items):
                var kept: [OrderedJSON] = []
                kept.reserveCapacity(items.count)
                for entry in items { kept.append(try value(entry)) }
                return .array(kept)
            case .object(let fields):
                guard item["$path"] != nil || item["$file"] != nil else {
                    var kept: [(String, OrderedJSON)] = []
                    for (key, entry) in fields { kept.append((key, try value(entry))) }
                    return .object(kept)
                }
                guard let path = item["$path"]?.text ?? item["$file"]?.text.map({ TrackDiscovery.join(source, $0) }) else {
                    throw Failure("The prepared song is incomplete.")
                }
                let real = ProjectManifest.realPath(path)
                if let asset = assets[real] { return .object([("$asset", .string(asset))]) }
                guard TrackDiscovery.isFile(real) else { return .null }
                if copied[real] == nil {
                    var name = (real as NSString).lastPathComponent
                    while name == document || files.contains(where: { $0.0 == name }) { name = "_" + name }
                    try add(real, name)
                    copied[real] = name
                }
                return .object([("$file", .string(copied[real]!))])
            default: return item
            }
        }
    }
}
