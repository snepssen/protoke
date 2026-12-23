import CPlatform
import Foundation
import ProtokeCore
import ProtokeProject

/// `diagnostics.Session`: the log of this run and the report Support shows.
/// Only events from the fixed list and typed facts ever enter either.
actor SupportSession {
    private static let renderers: Set<String> = ["metal", "webgpu", "compatibility"]
    private static let encoders: Set<String> = ["h264_mf", "h264_vaapi", "h264_nvenc", "hevc_mf", "hevc_vaapi", "hevc_nvenc",
                                                "libx264", "h264_videotoolbox", "hevc_videotoolbox"]
    private static let layers: Set<String> = ["image", "text", "visor", "waveform", "solid", "particles", "video", "mask",
                                              "frame-warp", "vhs", "extreme-strobe"]
    private let directory: URL
    private let known: OrderedJSON
    private let fields: [(String, OrderedJSON)]
    private let log: URL
    private var lock: Int
    private var events: [OrderedJSON] = []
    private var previous: [OrderedJSON] = []
    private var recovered = false
    private var snapshots: [(id: String, report: OrderedJSON, summary: String)] = []

    init(directory: URL, catalogue: OrderedJSON) throws {
        self.directory = directory
        known = catalogue["events"] ?? .object([])
        fields = catalogue["supportFields"]?.fields ?? []
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        log = directory.appendingPathComponent("session-\(Self.token()).json")
        lock = protoke_lock(Self.marker(log).path, 0, 1)
        guard lock >= 0 else { throw StudioAPI.Failure.request("The local diagnostics folder is unavailable.") }

        func modified(_ url: URL) -> Date { ((try? files.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast }
        let logs = ((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.range(of: "^session-[0-9a-f]{32}\\.json$", options: .regularExpression) != nil }
            .map { (url: $0, at: modified($0)) }.sorted { $0.at > $1.at }
        var latest: [OrderedJSON] = []
        for (index, entry) in logs.enumerated() where Self.isClosed(Self.marker(entry.url)) {
            if index >= 12 || entry.at < Date(timeIntervalSinceNow: -7 * 86_400) {
                try? files.removeItem(at: entry.url)
                try? files.removeItem(at: Self.marker(entry.url))
                continue
            }
            // One run of the app leaves a log here and, when Python was
            // needed, one of the service. The app's is often empty, and after
            // a crash the service still closes its own, a moment later.
            let (active, found) = Self.load(entry.url, known)
            if active {
                previous += found + (recovered ? [] : latest)
                recovered = true
                try? writeAtomically(OrderedJSON.object([("active", .bool(false)), ("events", .array(found))]).serialized(), to: entry.url)
            } else if latest.isEmpty { latest = found }
        }
        if recovered { events = [Self.event("SESSION.PREVIOUS_TERMINATION", known)!] } else { previous = latest }
        previous = Self.ordered(previous)
        try writeAtomically(Self.log(events, active: true), to: log)
    }

    private static func marker(_ log: URL) -> URL { log.deletingPathExtension().appendingPathExtension("lock") }
    private static func token() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    /// Whether the run that made this marker has ended.
    private static func isClosed(_ marker: URL) -> Bool {
        let lock = protoke_lock(marker.path, 0, 0)
        protoke_unlock(lock)
        return lock >= 0 || lock == -3
    }

    // MARK: Events

    /// Rebuilt from the fixed list, so nothing else can pass through a log.
    private static func event(_ code: String, _ known: OrderedJSON, from old: OrderedJSON? = nil, _ details: OrderedJSON? = nil) -> OrderedJSON? {
        guard let words = known[code]?.items?.compactMap(\.text), words.count == 3 else { return nil }
        let time: OrderedJSON
        if let old {
            let text = old["time"]?.text ?? ""
            time = text.range(of: "^[0-9T:+-]{25}$", options: .regularExpression) != nil ? .string(text) : .null
        } else {
            let form = DateFormatter()
            form.locale = Locale(identifier: "en_US_POSIX")
            form.timeZone = TimeZone(identifier: "UTC")
            form.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            time = .string(form.string(from: Date()) + "+00:00")
        }
        let old = old ?? details
        var event: [(String, OrderedJSON)] = [("code", .string(code)), ("component", .string(words[0])), ("stage", .string(words[1])),
                                              ("message", .string(words[2])), ("time", time)]
        func keep(_ key: String, _ allowed: (String) -> Bool) {
            if let value = old?[key]?.text, allowed(value) { event.append((key, .string(value))) }
        }
        keep("renderer", renderers.contains)
        keep("encoder", encoders.contains)
        keep("causedBy") { known[$0] != nil }
        let size = ["width", "height", "fps"].compactMap { old?[$0]?.double }
        if size.count == 3, size.allSatisfy({ $0 > 0 && $0 <= 8192 && $0 == $0.rounded() }) {
            event += zip(["width", "height", "fps"], size).map { ($0, .integer(Int($1))) }
        }
        return .object(event)
    }

    private static func load(_ log: URL, _ known: OrderedJSON) -> (active: Bool, events: [OrderedJSON]) {
        guard let data = try? Data(contentsOf: log), let stored = try? OrderedJSON.parse(data) else { return (false, []) }
        return (stored["active"]?.flag == true, clean(stored["events"], known))
    }

    private static func clean(_ events: OrderedJSON?, _ known: OrderedJSON) -> [OrderedJSON] {
        (events?.items ?? []).suffix(64).compactMap { old in old["code"]?.text.flatMap { event($0, known, from: old) } }
    }

    /// The newest 64, oldest first. Times are written alike by both backends, so they order as text.
    private static func ordered(_ events: [OrderedJSON]) -> [OrderedJSON] {
        events.enumerated().sorted { ($0.element["time"]?.text ?? "", $0.offset) < ($1.element["time"]?.text ?? "", $1.offset) }.map(\.element).suffix(64)
    }

    private static func log(_ events: [OrderedJSON], active: Bool) -> Data {
        OrderedJSON.object([("active", .bool(active)), ("events", .array(events))]).serialized()
    }

    /// - details: `renderer`, `encoder`, `width`, `height` and `fps`. Anything else is left out.
    func record(_ code: String, _ details: OrderedJSON? = nil) {
        guard let event = Self.event(code, known, from: nil, details) else { return }
        events = (events + [event]).suffix(64)
        // A disk failure can make even local logs unavailable.
        try? writeAtomically(Self.log(events, active: true), to: log)
    }

    /// Without this the next start reports an unexpected end.
    func close() {
        guard lock >= 0 else { return }
        try? writeAtomically(Self.log(events, active: false), to: log)
        protoke_unlock(lock)
        lock = -1
        try? FileManager.default.removeItem(at: Self.marker(log))
    }

    func recentProject() -> URL? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("last-project.json")),
              let path = (try? OrderedJSON.parse(data))?["folder"]?.text else { return nil }
        let folder = URL(fileURLWithPath: path)
        return TrackDiscovery.isFile(folder.appendingPathComponent(ProjectManifest.fileName).path) ? folder : nil
    }

    // MARK: Reports

    struct Facts: Sendable {
        var application: OrderedJSON
        var capabilities: OrderedJSON
        var dependencies: OrderedJSON
        var implementations: OrderedJSON
        /// The Python service's own report, when it is running.
        var peer: OrderedJSON?
        /// The built-in checks' last results, when they ran.
        var fixture: OrderedJSON?
    }

    func snapshot(_ facts: Facts) -> OrderedJSON {
        func text(_ value: String?) -> OrderedJSON { value.map(OrderedJSON.string) ?? .null }
        let all = Self.ordered(events + Self.clean(facts.peer?["events"], known))
        // A service that starts after another one died finds that one's log, and marks it as read.
        let crashed = facts.peer?["previousUnexpectedTermination"]?.flag == true
        let before = crashed ? Self.ordered(previous + Self.clean(facts.peer?["previousEvents"], known)) : previous
        let renderer = all.last { $0["renderer"] != nil }?["renderer"], encoder = all.last { $0["encoder"] != nil }?["encoder"]
        var report: [(String, OrderedJSON)] = [
            ("schema", .string("protoke-diagnostic")), ("version", .integer(1)), ("application", facts.application),
            ("system", Self.system()), ("graphics", Self.graphics(facts.capabilities)), ("dependencies", facts.dependencies),
            ("implementations", facts.implementations),
            ("selectedRenderer", renderer ?? .null), ("selectedEncoder", encoder ?? .null), ("events", .array(all)),
            ("previousEvents", .array(before)), ("previousUnexpectedTermination", .bool(recovered || crashed)),
        ]
        if let fixture = facts.fixture ?? facts.peer?["fixture"] { report.append(("fixture", fixture)) }
        let document = OrderedJSON.object(report), summary = Self.summary(document), id = Self.token()
        snapshots = (snapshots + [(id, document, summary)]).suffix(8)
        return .object([("snapshot", .string(id)), ("summary", .string(summary)), ("report", document),
                        ("reportJSON", .string(Self.dump(document))), ("recoveryAvailable", .bool(recentProject() != nil))])
    }

    static func tag(_ value: OrderedJSON?) -> OrderedJSON {
        guard let text = value?.text, text.range(of: "^[A-Za-z0-9 ._()+@-]{1,120}$", options: .regularExpression) != nil, !text.hasSuffix("\n") else { return .null }
        return .string(text)
    }

    static func version(_ text: String?) -> OrderedJSON {
        guard let text, let range = text.range(of: "^[0-9]+(\\.[0-9]+){0,4}", options: .regularExpression) else { return .null }
        return .string(String(text[range]))
    }

    private static func system() -> OrderedJSON {
        var host = ProtokeSystem()
        protoke_system(&host)
        func field<T>(_ value: T) -> String { withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        var release = field(host.release)
        #if os(macOS)
        if let data = try? Data(contentsOf: URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist")),
           let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let product = list["ProductVersion"] as? String { release = product }
        #endif
        return .object([("os", tag(.string(field(host.name)))), ("release", version(release)), ("architecture", tag(.string(field(host.machine)))),
                        ("physicalMemoryMiB", .integer(Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)))])
    }

    private static func graphics(_ found: OrderedJSON) -> OrderedJSON {
        func flag(_ key: String) -> OrderedJSON { .bool(found[key]?.flag == true) }
        func names(_ key: String, _ allowed: Set<String>) -> [OrderedJSON] { (found[key]?.items ?? []).filter { $0.text.map(allowed.contains) == true } }
        let device = found["renderer"], transports = names("coverageTransports", ["tiles", "atlas"])
        return .object([
            ("backend", found["backend"]?.text.map(renderers.contains) == true ? found["backend"]! : .null), ("ready", flag("ready")),
            ("device", .object(["name", "backend", "deviceType", "driver", "driverInfo"].map { ($0, tag(device?[$0])) })),
            ("software", .bool(device?["software"]?.flag == true)), ("offscreen", flag("offscreen")), ("directPreview", flag("interactiveSurface")),
            ("persistentPreview", flag("persistentPreview")), ("livePatch", flag("livePatch")), ("directEncoding", flag("directEncoding")),
            ("maxSize", found["maxSize"]?.double.map { .integer(Int($0)) } ?? .null),
            ("supportedLayers", .array(names("layers", layers))), ("compatibilityEffects", .array(names("unavailable", layers))),
            ("coverageTransports", .array(transports.isEmpty ? [.string("atlas")] : transports)),
        ])
    }

    static func dump(_ report: OrderedJSON) -> String { report.dumped(indent: 2, ascii: false) + "\n" }

    private static func summary(_ report: OrderedJSON) -> String {
        func text(_ path: String...) -> String? { path.reduce(report as OrderedJSON?) { $0?[$1] }?.text }
        let name = text("graphics", "device", "name") ?? "unavailable"
        let backend = text("graphics", "device", "backend") ?? text("graphics", "backend") ?? "unavailable"
        var lines = ["Protoke \(text("application", "version") ?? "None") (\(text("application", "variant") ?? "None"))",
                     "\(text("system", "os") ?? "None") \(text("system", "release") ?? "None") · \(text("system", "architecture") ?? "None")",
                     "Graphics · \(name) (\(backend)\(report["graphics"]?["software"]?.flag == true ? ", software" : ""))",
                     "Selected compositor · \(text("selectedRenderer") ?? "pending")", "Selected encoder · \(text("selectedEncoder") ?? "pending")"]
        for (part, counts) in report["implementations"]?.fields ?? [] {
            let used = (counts.fields ?? []).map { "\($0.0) ×\(Int($0.1.double ?? 0))" }
            if !used.isEmpty { lines.append("\(part) · \(used.joined(separator: ", "))") }
        }
        if report["previousUnexpectedTermination"]?.flag == true { lines.append("Previous desktop session ended unexpectedly.") }
        lines += (report["events"]?.items ?? []).suffix(8).map { "\($0["code"]?.text ?? "") · \($0["message"]?.text ?? "")" }
        return lines.joined(separator: "\n") + "\n"
    }

    func save(_ id: String?, to path: String, description: StudioSettings?) throws {
        guard let id, id.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw StudioAPI.Failure.request("Open a diagnostic preview before saving.")
        }
        guard let chosen = snapshots.first(where: { $0.id == id }) else {
            throw StudioAPI.Failure.request("Refresh the diagnostic preview before saving.")
        }
        let target = URL(fileURLWithPath: path)
        guard target.pathExtension.lowercased() == "zip" else { throw StudioAPI.Failure.request("Choose a new ZIP filename.") }
        var form = ["# Protoke support report"]
        for (key, title) in fields {
            form += ["", "## \(title.text ?? key)", description?[key]?.text.map { PythonWords.prefix($0, 4000) } ?? ""]
        }
        form += ["", "## Renderer, encoder and errors", chosen.summary, "## Diagnostic bundle", "See diagnostic.json for the complete structured data."]
        let archive = StoredZip.archive([("diagnostic.json", Data(Self.dump(chosen.report).utf8)), ("summary.txt", Data(chosen.summary.utf8)),
                                         ("reproduction.md", Data((form.joined(separator: "\n") + "\n").utf8))])
        do { try archive.write(to: target, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {
            throw StudioAPI.Failure.request("A file with that name already exists. Choose a new ZIP filename.")
        }
    }
}

/// A ZIP archive of a few small text files, without compression.
enum StoredZip {
    static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var body = Data(), directory = Data()
        func put(_ value: UInt32, _ bytes: Int, _ target: inout Data) { for shift in 0..<bytes { target.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(shift)))) } }
        let now = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let hour: Int = now.hour ?? 0, minute: Int = now.minute ?? 0, second: Int = now.second ?? 0
        let year: Int = max(1980, now.year ?? 1980) - 1980, month: Int = now.month ?? 1, dayOfMonth: Int = now.day ?? 1
        let time = UInt32(hour << 11 | minute << 5 | second / 2)
        let day = UInt32(year << 9 | month << 5 | dayOfMonth)
        for (name, data) in files {
            let offset = UInt32(body.count), sum = crc32(data)
            func header(_ target: inout Data) {
                for value in [20, 0x0800, 0, time, day] as [UInt32] { put(value, 2, &target) }
                for value in [sum, UInt32(data.count), UInt32(data.count)] { put(value, 4, &target) }
                put(UInt32(name.utf8.count), 2, &target)
                put(0, 2, &target)
            }
            put(0x0403_4B50, 4, &body)
            header(&body)
            body += Data(name.utf8) + data
            put(0x0201_4B50, 4, &directory)
            put(0x0314, 2, &directory)
            header(&directory)
            for value in [0, 0, 0] as [UInt32] { put(value, 2, &directory) }
            put(0o100600 << 16, 4, &directory)
            put(offset, 4, &directory)
            directory += Data(name.utf8)
        }
        let start = UInt32(body.count)
        body += directory
        put(0x0605_4B50, 4, &body)
        for value in [0, 0, UInt32(files.count), UInt32(files.count)] { put(value, 2, &body) }
        put(UInt32(directory.count), 4, &body)
        put(start, 4, &body)
        put(0, 2, &body)
        return body
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value >> 1 ^ (value & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
    }
}
