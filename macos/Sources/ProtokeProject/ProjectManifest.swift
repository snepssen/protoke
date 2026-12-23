import Foundation

/// The private `Protoke.project.json` manifest around a song's audio and
/// sidecars: the native form of `portable_project.read`, `location`,
/// `inspect` and `open_track`. It accepts and rejects exactly what the Python
/// studio does, with the same messages, so a project opens identically in
/// either.
public enum ProjectManifest {
    public static let fileName = "Protoke.project.json"
    public static let version = 1
    public static let maximumBytes = 4 * 1024 * 1024
    /// Machine-specific settings a project never carries.
    public static let settingExclusions: Set<String> = ["outputDir", "lyricsFile", "mwCmd", "cover"]
    /// Assets a project can hand to the studio when it opens.
    public static let openedAssets = ["master", "cover", "lyrics", "vocals", "direction"]

    public struct Failure: LocalizedError, Equatable, Sendable {
        public let errorDescription: String?
        public init(_ message: String) { errorDescription = message }
        public var message: String { errorDescription ?? "" }
    }

    public struct Issue: Equatable, Sendable {
        public let asset: String
        /// `missing` or `different-content`.
        public let status: String
    }

    public struct Opened: Sendable {
        /// Absolute paths, for the keys in `openedAssets` the project has.
        public let assets: [String: String]
        /// Project settings without `settingExclusions`, in saved order.
        public let settings: OrderedJSON
        /// Each declared stem with its resolved `path`.
        public let stems: [OrderedJSON]
        public let document: OrderedJSON
    }

    // MARK: Read

    public static func read(_ manifest: URL) throws -> OrderedJSON {
        let attributes = try FileManager.default.attributesOfItem(atPath: manifest.path)
        if let size = attributes[.size] as? NSNumber, size.intValue > maximumBytes {
            throw Failure("The project manifest is too large.")
        }
        let data: OrderedJSON
        do { data = try OrderedJSON.parse(Data(contentsOf: manifest)) }
        catch let error as OrderedJSON.Failure { throw Failure("The project manifest is not valid JSON: \(error.errorDescription ?? "")") }
        let assets = data["assets"]?.fields
        guard data.fields != nil, data["format"]?.text == "protoke-project", isVersion(data["version"]),
              let mode = data["mode"]?.text, ["portable", "referenced"].contains(mode),
              data["settings"]?.fields != nil, let assets, (1...64).contains(assets.count),
              assets.contains(where: { $0.0 == "master" }) else {
            throw Failure("This project manifest has an unsupported schema.")
        }
        let assetKeys = Set(assets.map(\.0))
        let stems = data["stems"] ?? .array([])
        guard let rows = stems.items, rows.count <= 32, rows.allSatisfy({ row in
            guard row.fields != nil, let asset = row["asset"]?.text, assetKeys.contains(asset),
                  let digest = row["sha256"]?.text else { return false }
            return FileIdentity.isDigest(digest)
        }) else {
            throw Failure("The project contains an invalid stem inventory.")
        }
        for (key, row) in assets {
            guard row.fields != nil, let path = row["path"]?.text,
                  let digest = row["sha256"]?.text, FileIdentity.isDigest(digest),
                  case .bool = row["external"] ?? .null,
                  key != "master" || TrackDiscovery.audioExtensions.contains(PythonText.casefold(PythonText.suffix(path))) else {
                throw Failure("The project contains an invalid asset reference.")
            }
            _ = try location(manifest, row, mode: mode)
        }
        return data
    }

    /// Python compares `data.get("version") != 1`, which a JSON `1.0` or `true` also passes.
    static func isVersion(_ value: OrderedJSON?) -> Bool {
        switch value {
        case .bool(let flag): flag
        case .number: value?.double == Double(version)
        default: false
        }
    }

    // MARK: Locations

    /// Where an asset record points. Portable assets must stay inside the project folder.
    public static func location(_ manifest: URL, _ record: OrderedJSON, mode: String) throws -> String {
        let path = record["path"]?.text ?? ""
        if record["external"]?.flag == true {
            guard mode == "referenced" else { throw Failure("Portable project assets must be inside the project folder.") }
            return purePath(path)
        }
        let parts = posixParts(path)
        if parts.isEmpty || path.hasPrefix("/") || parts.contains(where: { part in
            part == ".." || part == "." || part.contains(":") || part.contains("\\") || part.contains("\u{0}")
        }) {
            throw Failure("The project contains an unsafe relative asset reference.")
        }
        let root = (realPath(manifest.path) as NSString).deletingLastPathComponent
        let result = realPath(([root] + parts).joined(separator: "/"))
        guard Paths.isInside(result, root) else {
            throw Failure("A project asset points outside its folder.")
        }
        return result
    }

    /// `str(Path(path))`: repeated slashes, `.` segments and a trailing slash removed.
    static func purePath(_ path: String, windows: Bool = Paths.isWindows) -> String {
        let anchor = windows ? Paths.root(path, windows: true) ?? "" : path.hasPrefix("//") && !path.hasPrefix("///") ? "//" : (path.hasPrefix("/") ? "/" : "")
        let body = Paths.names(path, windows: windows).filter { $0 != "." }.joined(separator: "/")
        return body.isEmpty ? (anchor.isEmpty ? "." : anchor) : anchor + body
    }

    /// `PurePosixPath(path).parts` without the anchor: empty and `.` segments vanish.
    static func posixParts(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }
    }

    /// `Path.resolve()` (non-strict): symlinks resolved as far as the path exists. Unlike
    /// `realpath`, it keeps the capitals and accents a name was given with.
    public static func realPath(_ path: String) -> String {
        resolve(Paths.normalised(path), from: FileManager.default.currentDirectoryPath) { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) }
    }

    /// `os.path.normpath` of an absolute path. Links stay.
    package static func withoutDots(_ path: String) -> String { resolve(path, from: "/") { _ in nil } }

    static func resolve(_ path: String, from current: String, windows: Bool = Paths.isWindows, link: (String) -> String?) -> String {
        let current = Paths.normalised(current, windows: windows)
        var root = Paths.root(path, windows: windows) ?? Paths.root(current, windows: windows) ?? "/"
        var done: [Substring] = []
        var rest = Array(Paths.names(path, windows: windows).reversed())
        if !Paths.isAbsolute(path, windows: windows) { rest += Paths.names(current, windows: windows).reversed() }
        var links = 0
        while let part = rest.popLast() {
            if part == "." { continue }
            if part == ".." { _ = done.popLast(); continue }
            let here = root + (done + [part]).joined(separator: "/")
            // A link that leads back to itself stays as it is written.
            guard links < 64, let found = link(here) else { done.append(part); continue }
            let target = Paths.normalised(found, windows: windows)
            links += 1
            if let other = Paths.root(target, windows: windows) { (root, done) = (other, []) }
            rest += Paths.names(target, windows: windows).reversed()
        }
        return root + done.joined(separator: "/")
    }

    // MARK: Inspect and open

    /// Missing assets, and any immutable asset whose content changed. Without
    /// `verify`, only the master and the saved direction are hashed.
    public static func inspect(_ manifest: URL, verify: Bool = false) throws -> (document: OrderedJSON, issues: [Issue]) {
        let data = try read(manifest)
        let mode = data["mode"]!.text!
        var issues: [Issue] = []
        for (key, row) in data["assets"]!.fields! {
            let target = try location(manifest, row, mode: mode)
            if !TrackDiscovery.isFile(target) {
                issues.append(Issue(asset: key, status: "missing"))
            } else if (verify || key == "master" || key == "direction"), !(row["editable"]?.truthy ?? false),
                      try FileIdentity.sha256(of: URL(fileURLWithPath: target)) != row["sha256"]!.text! {
                issues.append(Issue(asset: key, status: "different-content"))
            }
        }
        return (data, issues)
    }

    public static func openTrack(_ manifest: URL) throws -> Opened {
        let (data, issues) = try inspect(manifest)
        let required = issues.map(\.asset).filter { $0 != "analysis" && $0 != PreparedSong.asset }
        if !required.isEmpty {
            throw Failure("Relink these project assets before opening: " + required.joined(separator: ", "))
        }
        let mode = data["mode"]!.text!
        let assets = data["assets"]!
        var values: [String: String] = [:]
        for key in openedAssets {
            if let record = assets[key] { values[key] = try location(manifest, record, mode: mode) }
        }
        let settings = OrderedJSON.object(data["settings"]!.fields!.filter { !settingExclusions.contains($0.0) })
        var stems: [OrderedJSON] = []
        for stem in data["stems"]?.items ?? [] {
            guard let key = stem["asset"]?.text, let record = assets[key] else {
                throw Failure("A declared project stem has no matching asset.")
            }
            var fields = stem.fields!.filter { $0.0 != "path" }
            let path = OrderedJSON.string(try location(manifest, record, mode: mode))
            if let at = stem.fields!.firstIndex(where: { $0.0 == "path" }) {
                fields.insert(("path", path), at: at)
            } else {
                fields.append(("path", path))
            }
            stems.append(.object(fields))
        }
        return Opened(assets: values, settings: settings, stems: stems, document: data)
    }
}
