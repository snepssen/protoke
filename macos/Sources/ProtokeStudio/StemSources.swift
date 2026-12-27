import Foundation
import ProtokeAudio
import ProtokeDirector
import ProtokeProject

/// `stem_evidence.sources`: the song and the stems that belong to it. Supplied
/// stems come from a project, a `.stems.json` list or a Stem Forge export, or
/// are found by their names. Every stem has to fit the song's own clock.
struct StemSources {
    typealias Failure = PreparedState.Unsupported
    struct Track {
        let id, role, path, sha256, origin: String
        let offset, duration, rate, channels, encodedOrigin: Int
        var row: PyDict {
            PyDict([("id", .str(id)), ("role", .str(role)), ("path", .str(path)), ("sha256", .str(sha256)), ("origin", .str(origin)), ("offsetUs", .int(offset)),
                    ("durationUs", .int(duration)), ("sampleRate", .int(rate)), ("channels", .int(channels)), ("encodedOriginUs", .int(encodedOrigin))])
        }
    }
    struct Row { let id, role, path: String; var offset = 0; let origin: String; var explicit = false }

    private(set) var tracks: [Track] = []
    private(set) var warnings: [String] = []

    static let origins = ["classified", "stem-forge", "discovered", "supplied", "separated"]
    static let audio: Set<String> = [".wav", ".flac", ".mp3", ".m4a", ".aac", ".aiff", ".opus", ".ogg"]
    private static let farthest = 600_000_000
    static let roles: [(String, [String])] = [
        ("vocals", ["vocal", "vocals", "lead vocal", "lead vocals"]), ("backing-vocals", ["backing vocal", "backing vocals", "backing", "choir"]),
        ("drums", ["drums", "drum", "drum kit", "kick drums"]), ("percussion", ["percussion"]), ("bass", ["bass"]),
        ("guitar", ["guitar", "guitars", "electric guitar", "acoustic guitar"]), ("piano", ["piano"]), ("keyboards", ["keys", "keyboard", "keyboards"]),
        ("synth", ["synth", "synths", "synthesizer", "synthesizers", "synthesisers"]), ("strings", ["strings"]), ("brass", ["brass"]),
        ("instrument", ["instrument", "instruments", "other", "melodic", "melodic other", "woodwinds"]),
        ("accompaniment", ["accompaniment", "instrumental", "no vocals"]), ("effects", ["fx", "sfx", "effects", "sound effects"]),
    ]

    /// - declared: a project's own stems, which are checked and never looked for.
    init(_ song: String, mode: String, ffprobe: String?, vocal: String?, separated: [(role: String, path: String)] = [], declared: [PyValue]? = nil) throws {
        let master = ProjectManifest.realPath(song), digest = try Self.digest(master), reference = try Self.probe(master, ffprobe)
        tracks = [Track(id: "master", role: "master", path: master, sha256: digest, origin: "master", offset: 0, duration: reference.duration,
                        rate: reference.rate, channels: reference.channels, encodedOrigin: reference.origin)]
        var rows: [Row] = []
        if mode != "master" {
            if let declared { rows = try Self.projectRows(declared) }
            else if let listed = try Self.listed(master, digest) { rows = listed }
            else if let exported = stemForge(master, digest) { rows = exported }
            else { rows = discovered(master, digest) }
            if let vocal {
                rows.removeAll { $0.role == "vocals" || $0.id == "vocals" }
                warnings.removeAll { $0.hasPrefix("Choose a vocals ") }
                rows.append(Row(id: "vocals", role: "vocals", path: vocal, origin: "supplied"))
            }
        }
        for (role, path) in separated where !rows.contains(where: { $0.role == role }) { rows.append(Row(id: role, role: role, path: path, origin: "separated")) }
        for row in rows {
            do {
                if tracks.contains(where: { $0.id == row.id }) { throw Failure("stem identifier has already been used.") }
                let found = try Self.probe(row.path, ffprobe)
                let overlap = min(reference.duration, row.offset + found.duration) - max(0, row.offset)
                let tolerance = max(120_000, min(2_000_000, reference.duration / 100))
                if overlap <= 0 || !row.explicit && abs(found.duration - reference.duration) > tolerance {
                    throw Failure("duration differs from the master. Declare its intentional offset or padding in the stem manifest.")
                }
                if !row.explicit, abs(found.origin - reference.origin) > 120_000 {
                    throw Failure("encoded time origin differs from the master. Declare its alignment in the stem manifest.")
                }
                let sum = try Self.digest(row.path)
                if sum == digest { throw Failure("audio is identical to the master.") }
                tracks.append(Track(id: row.id, role: row.role, path: row.path, sha256: sum, origin: row.origin, offset: row.offset,
                                    duration: found.duration, rate: found.rate, channels: found.channels, encodedOrigin: found.origin))
            } catch let error where !Task.isCancelled { warnings.append("\((row.path as NSString).lastPathComponent): \(error.localizedDescription)") }
        }
    }

    // MARK: Measures of a file

    /// Length, rate and start in microseconds. Compressed files carry an encoder delay that FFprobe reports.
    static func probe(_ path: String, _ ffprobe: String?) throws -> (duration: Int, rate: Int, channels: Int, origin: Int) {
        func whole(_ seconds: Double) -> Int { Int((seconds * 1e6).rounded(.toNearestOrEven)) }
        let own = try? AudioDecoder.info(URL(fileURLWithPath: path)), name = (path as NSString).lastPathComponent
        if let own, own.lossless, own.frames > 0 { return (whole(Double(own.frames) / Double(own.rate)), own.rate, own.channels, 0) }
        guard let ffprobe else {
            guard let own, own.frames > 0 else { throw Failure("\(name) needs FFmpeg, which was not found.") }
            return (whole(Double(own.frames) / Double(own.rate)), own.rate, own.channels, 0)
        }
        let answer = try HelperProcess(URL(fileURLWithPath: ffprobe), ["-v", "error", "-select_streams", "a:0", "-show_entries", "stream=sample_rate,channels,start_time,duration:format=duration",
                                                                              "-of", "json", path], timeout: 30, captureOutput: true).runAndWait()
        let found = try PyValue.parse(answer), stream = found["streams"]?.listValue?.first
        func number(_ value: PyValue?) -> Double? { value.flatMap { $0.number ?? $0.string.flatMap(Double.init) } }
        guard let duration = number(stream?["duration"]) ?? number(found["format"]?["duration"]), let rate = number(stream?["sample_rate"]), let channels = number(stream?["channels"]) else {
            throw Failure("\(name) has no audio.")
        }
        let origin = number(stream?["start_time"]) ?? 0
        guard duration.isFinite, duration > 0, duration < 1e6, origin.isFinite, abs(origin) < 1e6, (8_000...384_000).contains(rate), (1...8).contains(channels) else {
            throw Failure("\(name) has unsupported audio metadata.")
        }
        return (whole(duration), Int(rate), Int(channels), whole(origin))
    }

    private static func digest(_ path: String) throws -> String { try FileIdentity.sha256(of: URL(fileURLWithPath: path)) }

    // MARK: Where stems come from

    private static func isIdentifier(_ text: String) -> Bool { text.range(of: "^[a-zA-Z0-9_-]{1,48}$", options: .regularExpression) != nil && !text.contains("\n") }
    private static func isRole(_ text: String) -> Bool { text.range(of: "^[a-z][a-z0-9-]{0,47}$", options: .regularExpression) != nil && !text.contains("\n") }
    private static func isAudio(_ path: String) -> Bool { audio.contains(PythonText.casefold(PythonText.suffix(path))) }
    private static func stem(_ path: String) -> String { let name = (path as NSString).lastPathComponent; return String(name.dropLast(PythonText.suffix(name).count)) }
    private static func isInside(_ path: String, _ folder: String) -> Bool { Paths.isInside(path, folder) }

    /// Lower-case words of a file name, one space apart.
    static func label(_ name: String) -> String {
        String(String.UnicodeScalarView(PythonText.casefold(name).unicodeScalars.map { $0 != "_" && PythonText.isWord($0) ? $0 : " " })).split(separator: " ").joined(separator: " ")
    }

    private static func projectRows(_ declared: [PyValue]) throws -> [Row] {
        var rows: [Row] = []
        for entry in declared {
            let offset = entry["offsetUs"] ?? 0, origin = entry["origin"]?.string ?? "classified"
            guard let id = entry["id"]?.string, isIdentifier(id), id != "master", !rows.contains(where: { $0.id == id }), let role = entry["role"]?.string, role != "master", isRole(role),
                  let offset = offset.integer, abs(offset) <= farthest, origins.contains(origin), let path = entry["path"]?.string, isAudio(path), try digest(path) == entry["sha256"]?.string else {
                throw Failure("A declared project stem has invalid timing or content.")
            }
            rows.append(Row(id: id, role: role, path: path, offset: offset, origin: origin, explicit: entry["checked"] != .bool(false)))
        }
        return rows
    }

    /// The song's own `.stems.json`, if it has one.
    private static func listed(_ master: String, _ digest: String) throws -> [Row]? {
        let sidecar = PythonPath.replacingSuffix(master, with: ".stems.json"), name = (sidecar as NSString).lastPathComponent, folder = (sidecar as NSString).deletingLastPathComponent
        guard FileManager.default.fileExists(atPath: sidecar) else { return nil }
        let data = readTable(sidecar)
        guard data["version"]?.number == 1, data["masterSHA256"]?.string == digest, let stems = data["stems"]?.listValue, stems.count <= 32 else {
            throw Failure("\(name) needs version 1 and the SHA-256 of this master.")
        }
        var rows: [Row] = []
        for entry in stems {
            guard let id = entry["id"]?.string, let file = entry["path"]?.string else { throw Failure("\(name) has an entry without a valid id or path.") }
            let path = ProjectManifest.realPath(Paths.isAbsolute(file) ? file : TrackDiscovery.join(folder, file)), offset = entry["offsetUs"] ?? 0
            guard isIdentifier(id), id != "master", !rows.contains(where: { $0.id == id }), path != master, isInside(path, folder), isAudio(path), let offset = offset.integer, abs(offset) <= farthest else {
                throw Failure("Invalid stem entry \(id) in \(name).")
            }
            if let checksum = entry["sha256"], !checksum.isNone {
                guard let checksum = checksum.string, TrackDiscovery.isFile(path), try Self.digest(path) == checksum else { throw Failure("The SHA-256 for \(id) differs from \(name).") }
            }
            guard let role = (entry["role"] ?? "instrument").string, isRole(role), role != "master" else { throw Failure("Invalid role for \(id) in \(name).") }
            let origin = entry["origin"]?.string ?? ""
            rows.append(Row(id: id, role: role, path: path, offset: offset, origin: origins.contains(origin) ? origin : "classified", explicit: true))
        }
        return rows
    }

    private static func entries(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted(by: OrderedJSON.precedes).map { TrackDiscovery.join(folder, $0) }
    }

    /// A Stem Forge export beside the song. Only its list of files is read.
    private mutating func stemForge(_ master: String, _ digest: String) -> [Row]? {
        let folder = (master as NSString).deletingLastPathComponent, song = (master as NSString).lastPathComponent
        var matches: [(report: String, inventory: [PyValue])] = []
        for report in Self.entries(folder).filter({ $0.hasSuffix(".stemforge.json") }).prefix(32) {
            guard Self.isInside(ProjectManifest.realPath(report), folder) else { continue }
            let data = readTable(report, limit: 16 * 1024 * 1024)
            guard data["format"] == "stem-forge-export", data["formatVersion"]?.number == 1, let inventory = data["outputs"]?.listValue, inventory.allSatisfy({ $0.dictValue != nil }) else { continue }
            if inventory.contains(where: { $0["kind"] == "master" && $0["file"]?.string == song && $0["sha256"]?.string == digest }) { matches.append((report, inventory)) }
        }
        guard let (report, inventory) = matches.first else { return nil }
        if matches.count > 1 {
            warnings.append("Choose one Stem Forge collection in \(Self.stem(master)).stems.json. Several export inventories match.")
            return []
        }
        let name = (report as NSString).lastPathComponent
        var rows: [Row] = []
        for entry in inventory.prefix(32) {
            guard entry["kind"] == "stem", let raw = entry["group"]?.string else { continue }
            let id = raw.replacingOccurrences(of: "_", with: "-")
            guard !rows.contains(where: { $0.id == id }), Self.isRole(id), id != "master" else { warnings.append("Conflicting stem group \(raw) in \(name)."); continue }
            do {
                guard let file = entry["file"]?.string else { throw Failure("stem path or SHA-256 differs") }
                let path = ProjectManifest.realPath(Paths.isAbsolute(file) ? file : TrackDiscovery.join(folder, file))
                guard Self.isInside(path, folder), Self.isAudio(path), path != master, try Self.digest(path) == entry["sha256"]?.string else { throw Failure("stem path or SHA-256 differs") }
                rows.append(Row(id: id, role: id == "melodic" ? "instrument" : id, path: path, origin: "stem-forge"))
            } catch { warnings.append("Verify the \(id) audio listed by \(name). \(error.localizedDescription)") }
        }
        return rows
    }

    /// Files named after the song and an instrument, beside it or in its stems folder.
    private mutating func discovered(_ master: String, _ digest: String) -> [Row] {
        let folder = (master as NSString).deletingLastPathComponent, name = Self.label(Self.stem(master)), shared = TrackDiscovery.join(folder, "stems")
        var folders = [" Stems", " (Stems)"].map { TrackDiscovery.join(folder, Self.stem(master) + $0) }
        // A folder that is just called "stems" has to hold this song as its reference.
        for place in [folder, shared] where Self.entries(place).contains(where: { file in
            ["master", "reference"].contains(Self.label(Self.stem(file))) && Self.isAudio(file) && TrackDiscovery.isFile(file) && (try? Self.digest(file)) == digest
        }) { folders.append(shared); break }
        func rest(_ text: String) -> String { text.hasPrefix(name + " ") ? String(text.dropFirst(name.count + 1)) : text }
        var candidates = Self.entries(folder).map { ($0, Self.label(Self.stem($0))) }.filter { $0.1.hasPrefix(name + " ") }.map { ($0.0, rest($0.1)) }
        for place in folders { candidates += Self.entries(place).map { ($0, rest(Self.label(Self.stem($0)))) } }
        var found: [String: Set<String>] = [:]
        for (file, text) in candidates {
            let path = ProjectManifest.realPath(file)
            guard path != master, TrackDiscovery.isFile(file), Self.isAudio(file), Self.isInside(path, folder) else { continue }
            let part = text.replacingOccurrences(of: "^\\d+\\s+", with: "", options: .regularExpression)
            for (role, names) in Self.roles where names.contains(part) { found[role, default: []].insert(path) }
        }
        return found.keys.sorted().compactMap { role in
            let paths = found[role]!
            if paths.count == 1 { return Row(id: role, role: role, path: paths.first!, origin: "discovered") }
            warnings.append("Choose a \(role) source in \(Self.stem(master)).stems.json. Candidates: "
                + paths.map { ($0 as NSString).lastPathComponent }.sorted(by: OrderedJSON.precedes).joined(separator: ", "))
            return nil
        }
    }
}
