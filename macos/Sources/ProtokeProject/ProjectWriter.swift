import Foundation

/// Saves a prepared song as a project folder and relinks a project's files:
/// the native form of `portable_project.create` and `relink`. The files are the
/// same, byte for byte (`scripts/project_save_oracle.py`).
///
/// A project is built in a hidden folder beside its destination and gets its
/// name when it is complete, so an interrupted save never looks like a project.
public enum ProjectWriter {
    typealias Failure = ProjectManifest.Failure

    static let sidecars = [".words.json", ".json", ".written-lyrics.json", ".corrected.json", ".sync.json",
                           ".phonetics.json", ".karaoke.json", ".performance.json", ".performance.sync.json",
                           ".observation.sync.json", ".visual.json", ".scene.json"]
    /// Settings a portable project repeats in its `.visual.json`.
    static let visualSettings = ["automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode",
                                 "lyricFree", "director", "directorIntensity", "directorCreativity", "directorAesthetic",
                                 "directorSeed", "directorReducedMotion", "directorGeneration", "directorProfile", "directorPitch",
                                 "directorArtwork", "directorReducedFlashing", "directorLocks",
                                 "directorLook", "directorDance", "directorSubjects", "directorBankLeft", "directorBankRight",
                                 "directorBarHeight", "directorBarBaseline", "directorBarReach",
                                 "directorMotion", "directorAbsurdity", "directorEffects"]

    // MARK: Create

    /// The song to save, as `native_project.py` sends it:
    /// `{destination, packed, includeEvidence, settings, prepared, stems, direction, document}`.
    public static func create(_ request: OrderedJSON) throws -> URL {
        guard let wanted = request["destination"]?.text, !wanted.isEmpty, let packed = request["packed"]?.flag,
              let settings = request["settings"], settings.fields != nil,
              let prepared = request["prepared"], let audio = prepared["audio"]?.text,
              let sources = request["stems"]?.items else { throw Failure("The request to save a project is incomplete.") }
        let destination = ProjectManifest.realPath(wanted)
        let master = ProjectManifest.realPath(audio)
        guard TrackDiscovery.isFile(master) else { throw Failure("The song to save is missing.") }
        guard !FileManager.default.fileExists(atPath: destination) else { throw Failure("File exists: \(destination)") }
        let parent = (destination as NSString).deletingLastPathComponent
        let stage = TrackDiscovery.join(parent, ".\((destination as NSString).lastPathComponent).\(UUID().uuidString)")
        try ExactFiles.makeFolder(stage)
        do {
            var draft = Draft(root: stage, packed: packed)
            try draft.fill(master: master, prepared: prepared, settings: settings, sources: sources,
                           direction: request["direction"] ?? .null, document: request["document"]?.text, includeEvidence: request["includeEvidence"]?.flag == true)
            guard !FileManager.default.fileExists(atPath: destination) else { throw Failure("File exists: \(destination)") }
            try ExactFiles.move(stage, destination)
        } catch {
            try? FileManager.default.removeItem(atPath: stage)
            throw error
        }
        return URL(fileURLWithPath: destination).appendingPathComponent(ProjectManifest.fileName)
    }

    private struct Draft {
        let root: String
        let packed: Bool
        var records: [(String, OrderedJSON)] = []
        var copied: [String: String] = [:]
        /// The asset that each original file became, by its real path.
        var origins: [String: String] = [:]

        init(root: String, packed: Bool) { self.root = root; self.packed = packed }

        func record(_ key: String) -> OrderedJSON? { records.first { $0.0 == key }?.1 }
        mutating func set(_ key: String, _ value: OrderedJSON) {
            if let at = records.firstIndex(where: { $0.0 == key }) { records[at].1 = value } else { records.append((key, value)) }
        }
        func inside(_ relative: String) -> String { TrackDiscovery.join(root, relative) }

        /// Copies a file into the project, or refers to it. False when there is no such file.
        @discardableResult
        mutating func add(_ key: String, _ origin: String?, _ relative: String, editable: Bool = false) throws -> Bool {
            guard let origin, !origin.isEmpty, TrackDiscovery.isFile(origin) else { return false }
            let source = ProjectManifest.realPath(origin)
            if origins[source] == nil { origins[source] = key }
            let digest = try FileIdentity.sha256(of: URL(fileURLWithPath: source))
            if packed {
                let target = inside(relative)
                try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                // The same recording under two names takes the space of one.
                if editable || copied[digest].map({ !ExactFiles.link($0, target) }) ?? true {
                    try ProjectWriter.copyContents(source, target)
                }
                if !editable { copied[digest] = target }
            }
            set(key, .object([("sha256", .string(digest)), ("editable", .bool(editable)), ("external", .bool(!packed)),
                              ("path", .string(packed ? relative : source))]))
            return true
        }

        /// Writes a document of the project itself and answers its checksum.
        func write(_ value: OrderedJSON, _ relative: String) throws -> String {
            let data = value.serialized()
            try writeAtomically(data, toPath: inside(relative))
            return FileIdentity.sha256(of: data)
        }

        mutating func fill(master: String, prepared: OrderedJSON, settings: OrderedJSON, sources: [OrderedJSON],
                           direction: OrderedJSON, document: String?, includeEvidence: Bool) throws {
            let name = ProjectWriter.safeName(master)
            let primary = name + PythonText.suffix(master).lowercased()
            try add("master", master, primary)
            for key in ["lyrics", "cover"] {
                guard let source = prepared[key]?.text, !source.isEmpty,
                      key != "cover" || prepared["defaultCover"]?.truthy != true else { continue }
                try add(key, source, name + PythonText.suffix(source).lowercased())
                if key == "cover" {
                    try add("artwork-protection", ProjectWriter.withSuffix(source, ".protect.png"), name + ".protect.png")
                }
            }
            for suffix in ProjectWriter.sidecars {
                var candidate = ProjectWriter.withSuffix(master, suffix)
                if packed, suffix == ".words.json", let raw = prepared["rawTranscript"]?.text, !raw.isEmpty { candidate = raw }
                try add("timing" + suffix, candidate, name + suffix, editable: true)
            }
            let digest = record("master")!["sha256"]!
            if packed {
                let visual = ProjectWriter.withSuffix(primary, ".visual.json")
                let kept = ProjectWriter.visualSettings.compactMap { key in settings[key].map { (key, $0) } }
                let sum = try write(.object([("version", .integer(1)), ("masterSHA256", digest), ("settings", .object(kept))]), visual)
                set("timing.visual.json", .object([("path", .string(visual)), ("external", .bool(false)),
                                                   ("editable", .bool(true)), ("sha256", .string(sum))]))
                if record("timing.performance.json") != nil {
                    try performance(prepared["performance"] ?? .null, ProjectWriter.withSuffix(primary, ".performance.json"),
                                    beside: master, includeEvidence: includeEvidence)
                }
            }
            let stems = try self.stems(sources)
            if packed, !stems.isEmpty {
                _ = try write(.object([("version", .integer(1)), ("masterSHA256", digest), ("stems", .array(stems))]),
                              ProjectWriter.withSuffix(primary, ".stems.json"))
            } else if !packed {
                try add("stem-inventory", ProjectWriter.withSuffix(master, ".stems.json"), "unused", editable: true)
            }
            if let vocal = prepared["vocals"]?.text, !vocal.isEmpty {
                let real = ProjectManifest.realPath(vocal)
                for entry in stems where entry["offsetUs"]?.double == 0 {
                    let origin = sources.first { $0["id"] == entry["id"] }?["path"]?.text ?? ""
                    guard ProjectManifest.realPath(origin) == real else { continue }
                    set("vocals", record(entry["asset"]!.text!)!)
                    break
                }
            }
            if settings["director"]?.truthy == true, direction.truthy {
                let sum = try write(direction, "Direction.json")
                set("direction", .object([("path", .string("Direction.json")), ("external", .bool(false)),
                                          ("editable", .bool(false)), ("sha256", .string(sum))]))
            }
            if let document, !document.isEmpty {
                let sum = try PreparedSong.embed(document, into: inside(PreparedSong.folder), assets: origins)
                set(PreparedSong.asset, .object([("path", .string(PreparedSong.folder + "/" + PreparedSong.document)), ("external", .bool(false)),
                                                 ("editable", .bool(false)), ("sha256", .string(sum))]))
            }
            let carried = settings.fields!.filter { !ProjectManifest.settingExclusions.contains($0.0) }
            _ = try write(.object([
                ("format", .string("protoke-project")), ("version", .integer(ProjectManifest.version)),
                ("mode", .string(packed ? "portable" : "referenced")), ("assets", .object(records)),
                ("settings", .object(carried)), ("stems", .array(stems)), ("analysisEvidence", .bool(record("analysis") != nil)),
            ]), ProjectManifest.fileName)
        }

        /// The song's performance timing, with its acoustic report beside it or left out.
        private mutating func performance(_ prepared: OrderedJSON, _ snapshot: String, beside master: String, includeEvidence: Bool) throws {
            var timing = prepared
            if timing["lines"]?.truthy != true {
                timing = (try? Data(contentsOf: URL(fileURLWithPath: inside(snapshot)))).flatMap(OrderedJSON.python) ?? .object([])
            }
            var saved = timing.fields ?? []
            var report: String?
            if let value = timing["report"], value.truthy {
                guard let path = value.text else { throw Failure("The song's acoustic report has no path.") }
                report = Paths.isAbsolute(path) ? path : TrackDiscovery.join((master as NSString).deletingLastPathComponent, path)
            }
            let kept = try includeEvidence && add("analysis", report, "Evidence/acoustic.json")
            let value: OrderedJSON = kept ? .string("Evidence/acoustic.json") : .null
            if let at = saved.firstIndex(where: { $0.0 == "report" }) { saved[at].1 = value } else { saved.append(("report", value)) }
            let sum = try write(.object(saved), snapshot)
            set("timing.performance.json", record("timing.performance.json")!.replacing("sha256", .string(sum)))
        }

        private mutating func stems(_ sources: [OrderedJSON]) throws -> [OrderedJSON] {
            var rows: [OrderedJSON] = []
            for source in sources {
                guard let id = source["id"]?.text, let role = source["role"] else { throw Failure("A stem of the song has no identity.") }
                if id == "master" { continue }
                guard (1...48).contains(id.utf8.count), id.utf8.allSatisfy({
                    (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x5F || $0 == 0x2D
                }) else { throw Failure("The project contains an invalid stem identifier.") }
                guard let path = source["path"]?.text else { throw Failure("A stem of the song has no file.") }
                let key = "stem-" + id
                guard try add(key, path, "Stems/" + id + PythonText.suffix(path).lowercased()), let record = record(key) else { continue }
                rows.append(.object([("id", .string(id)), ("role", role), ("offsetUs", source["offsetUs"] ?? .integer(0)),
                                     ("origin", source["origin"] ?? .string("classified")), ("asset", .string(key)),
                                     ("sha256", record["sha256"]!), ("path", record["path"]!)]))
            }
            return rows
        }
    }

    // MARK: Relink

    /// Points a project at a file that moved. Only the original content is accepted, except that
    /// with `edited` a file the project lets change, such as its timing, may have changed.
    public static func relink(_ manifest: URL, asset: String, to file: String, edited: Bool = false) throws {
        let replacement = ProjectManifest.realPath(file)
        guard TrackDiscovery.isFile(replacement) else { throw Failure("The replacement file is missing.") }
        let data = try ProjectManifest.read(manifest)
        let mode = data["mode"]!.text!
        var assets = data["assets"]!.fields!
        guard let index = assets.firstIndex(where: { $0.0 == asset }) else { throw Failure("The project has no such asset.") }
        let row = assets[index].1
        func identity(_ path: String) throws -> String { try FileIdentity.sha256(of: URL(fileURLWithPath: path)) }
        guard try edited && row["editable"]?.truthy == true || identity(replacement) == row["sha256"]!.text! else {
            throw Failure("The replacement is different from the project's original asset.")
        }
        func pointed(_ row: OrderedJSON, _ path: String) -> OrderedJSON {
            row.replacing("path", .string(path)).replacing("external", .bool(true))
        }
        guard mode == "referenced" else {
            let target = try ProjectManifest.location(manifest, row, mode: mode)
            if FileManager.default.fileExists(atPath: target) {
                if try identity(target) == row["sha256"]!.text! { return }
                throw Failure("Move the conflicting file aside before relinking.")
            }
            try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            return try publishCopy(replacement, target)
        }
        if asset == "master" {
            // The song's timing lives beside it, so it moves along. Nothing is written if one would be lost.
            var moves: [(source: String, target: String, index: Int)] = []
            for suffix in sidecars {
                guard let at = assets.firstIndex(where: { $0.0 == "timing" + suffix }) else { continue }
                let source = try ProjectManifest.location(manifest, assets[at].1, mode: mode)
                let target = withSuffix(replacement, suffix)
                if source == target || !TrackDiscovery.isFile(source) { continue }
                if FileManager.default.fileExists(atPath: target), try identity(target) != identity(source) {
                    throw Failure("Existing \(suffix) differs from the project. Preserve both before relinking.")
                }
                moves.append((source, target, at))
            }
            for move in moves {
                if !FileManager.default.fileExists(atPath: move.target) { try publishCopy(move.source, move.target) }
                assets[move.index].1 = pointed(assets[move.index].1, move.target)
            }
        }
        assets[index].1 = pointed(assets[index].1, replacement)
        try writeAtomically(data.replacing("assets", .object(assets)).respelled().serialized(), toPath: manifest.path)
    }

    // MARK: Files

    /// Copies beside the target first, and never over a file that appeared meanwhile.
    static func publishCopy(_ source: String, _ target: String) throws {
        let staged = TrackDiscovery.join((target as NSString).deletingLastPathComponent, ".\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(atPath: staged) }
        try copyContents(source, staged)
        guard ExactFiles.link(staged, target) else { throw Failure("Could not write \((target as NSString).lastPathComponent) without replacing a file.") }
    }

    /// The contents only: a copy gets ordinary permissions, not those of a private original.
    static func copyContents(_ source: String, _ target: String) throws {
        let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: source))
        defer { try? input.close() }
        let output = try ExactFiles.create(target)
        defer { try? output.close() }
        while let block = try input.read(upToCount: 1 << 22), !block.isEmpty { try output.write(contentsOf: block) }
    }

    /// `Path(path).with_suffix(suffix)`.
    static func withSuffix(_ path: String, _ suffix: String) -> String {
        String(path.dropLast(PythonText.suffix(path).count)) + suffix
    }

    /// A name every file system takes, from the song's own.
    static func safeName(_ master: String) -> String {
        let file = (master as NSString).lastPathComponent
        let stem = String(file.dropLast(PythonText.suffix(file).count))
        var scalars = stem.unicodeScalars.map { $0.value < 0x20 || "<>:\"/\\|?*".unicodeScalars.contains($0) ? "_" : $0 }
        func edge(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "." }
        while let first = scalars.first, edge(first) { scalars.removeFirst() }
        while let last = scalars.last, edge(last) { scalars.removeLast() }
        var name = ""
        name.unicodeScalars.append(contentsOf: scalars.prefix(96))
        if name.isEmpty { name = "Song" }
        let upper = name.uppercased()
        let numbered = upper.utf8.count == 4 && ["COM", "LPT"].contains(String(upper.prefix(3))) && ("1"..."9").contains(upper.suffix(1))
        return numbered || ["CON", "PRN", "AUX", "NUL"].contains(upper) ? "_" + name : name
    }
}

extension OrderedJSON {
    /// The object with one value changed in place, or added at the end.
    func replacing(_ key: String, _ value: OrderedJSON) -> OrderedJSON {
        guard var fields else { return self }
        if let at = fields.firstIndex(where: { $0.0 == key }) { fields[at].1 = value } else { fields.append((key, value)) }
        return .object(fields)
    }

    /// The document as `json.dumps(json.loads(text))` spells it: `1.50` becomes `1.5`, `-0` becomes `0`.
    func respelled() -> OrderedJSON {
        switch self {
        case .number(let literal):
            if literal.hasSuffix("NaN") || literal.hasSuffix("Infinity") { return self }
            if literal.utf8.contains(where: { $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") }) {
                return Double(literal).map(OrderedJSON.double) ?? self
            }
            return literal == "-0" ? .number("0") : self
        case .array(let items): return .array(items.map { $0.respelled() })
        case .object(let fields): return .object(fields.map { ($0.0, $0.1.respelled()) })
        default: return self
        }
    }

    /// `json.loads(bytes)`, or nil where Python raises an error.
    static func python(_ data: Data) -> OrderedJSON? {
        let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        guard String(data: bytes, encoding: .utf8) != nil else { return nil }
        return try? parse(Data(bytes)).respelled()
    }
}
