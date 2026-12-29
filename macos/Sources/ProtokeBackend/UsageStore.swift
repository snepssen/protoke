import Foundation
import ProtokeCore
import ProtokeDirector
import ProtokeProject
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// `render_usage.Store`: export counts and saved looks, in the database the
/// Python service also uses.
actor UsageStore {
    struct Failure: LocalizedError { let errorDescription: String? }

    private static let schema = """
    CREATE TABLE IF NOT EXISTS looks (
        id TEXT PRIMARY KEY, settings TEXT NOT NULL, uses INTEGER NOT NULL,
        last_used TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS recent (
        id INTEGER PRIMARY KEY, look_id TEXT NOT NULL, at TEXT NOT NULL,
        effects TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS effects (
        effect TEXT PRIMARY KEY, uses INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS presets (
        name TEXT PRIMARY KEY COLLATE NOCASE, look_id TEXT NOT NULL
    );
    """
    private let file: URL

    init(folder: URL) { file = folder.appendingPathComponent("render-usage.sqlite3") }

    private func open<Result>(_ work: (OpaquePointer) throws -> Result) throws -> Result {
        #if !canImport(SQLite3)
        guard protoke_sqlite() != nil else {
            throw Failure(errorDescription: "Render statistics and saved looks need SQLite, which was not found. Install libsqlite3-0 with your package manager.")
        }
        #endif
        do { try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) } catch {
            throw Failure(errorDescription: "Could not read render statistics: \(error.localizedDescription)")
        }
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close_v2(handle) }
        guard opened == SQLITE_OK, let handle else { throw Failure(errorDescription: "Could not read render statistics: unable to open database file") }
        sqlite3_busy_timeout(handle, 5000)
        try run(handle, Self.schema)
        return try work(handle)
    }

    private func problem(_ db: OpaquePointer) -> Failure {
        Failure(errorDescription: "Could not read render statistics: \(String(cString: sqlite3_errmsg(db)))")
    }

    private func run(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw problem(db) }
    }

    /// Rows as text; every column here is text or a count.
    private func rows(_ db: OpaquePointer, _ sql: String, _ values: [String] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw problem(db) }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            sqlite3_bind_text(statement, Int32(offset + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        var found: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                found.append((0..<sqlite3_column_count(statement)).map { sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? "" })
            case SQLITE_DONE: return found
            default: throw problem(db)
            }
        }
    }

    func snapshot() throws -> OrderedJSON {
        try open { db in
            // One view of the database, even while an export is being counted.
            try run(db, "BEGIN")
            defer { sqlite3_exec(db, "COMMIT", nil, nil, nil) }
            func json(_ text: String) throws -> OrderedJSON { try OrderedJSON.parse(Data(text.utf8)) }
            /// Says "lines" for a look that was saved with them, so applying it leaves Fixed Focus.
            func whole(_ text: String) throws -> OrderedJSON {
                guard case .object(let fields) = try json(text), !fields.contains(where: { $0.0 == "lyricDisplay" }) else { return try json(text) }
                return .object(fields + [("lyricDisplay", .string("lines"))])
            }
            let looks = try rows(db, "SELECT id, settings, uses FROM looks WHERE uses > 0 ORDER BY uses DESC, last_used DESC, id")
                .map { (id: $0[0], settings: try whole($0[1]), count: Int($0[2]) ?? 0) }
            let effects = try rows(db, "SELECT effect, uses FROM effects ORDER BY uses DESC, effect")
            let presets = try rows(db, "SELECT presets.name, looks.settings FROM presets JOIN looks ON looks.id = presets.look_id ORDER BY presets.name")
            let recent = try rows(db, "SELECT recent.at, looks.settings, recent.effects FROM recent JOIN looks ON looks.id = recent.look_id ORDER BY recent.id DESC LIMIT 8")
            var choices: [(key: String, count: Int)] = []
            for look in looks where look.settings["visualMode"]?.text == "party" {
                let controls = look.settings["motionControls"] ?? .null
                guard controls == .null || controls["frame"]?.truthy == true else { continue }
                let key = look.settings["partyEffect"]?.text ?? "shuffle"
                if let known = choices.firstIndex(where: { $0.key == key }) { choices[known].count += look.count } else { choices.append((key, look.count)) }
            }
            // `Counter.most_common`: equal counts stay in the order they were met.
            let ranked = choices.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.map(\.element)
            func counted(_ key: String, _ count: Int) -> OrderedJSON { .object([("key", .string(key)), ("count", .integer(count))]) }
            return .object([
                ("total", .integer(looks.reduce(0) { $0 + $1.count })),
                ("popular", .array(looks.prefix(6).map { .object([("id", .string($0.id)), ("settings", $0.settings), ("count", .integer($0.count))]) })),
                ("choices", .array(ranked.map { counted($0.key, $0.count) })),
                ("effects", .array(effects.map { counted($0[0], Int($0[1]) ?? 0) })),
                ("presets", .array(try presets.map { .object([("name", .string($0[0])), ("settings", try whole($0[1]))]) })),
                ("recent", .array(try recent.map { .object([("at", .string($0[0])), ("settings", try whole($0[1])), ("effects", try json($0[2]))]) })),
            ])
        }
    }

    private static let lookKeys = [
        "format", "lyricPalette", "accent", "active", "inactive", "activeColors", "effectColors", "font", "sizeMode", "smartSize", "spacing", "lineCount",
        "lyricPosition", "visualMode", "extremeMode", "partyEffect", "bpm", "motionControls", "waveform", "faceColor", "facePlacement", "faceScale", "faceGlow",
        "faceMotion", "faceVocals", "faceStyle", "faceColumns", "faceBlink", "faceDials", "faceExpression", "separateVocals", "separationQuality",
        "automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode",
    ]

    /// The part of a song's settings that is its look, and its identity.
    static func look(_ settings: PyValue) throws -> (id: String, text: String) {
        var look = PyDict(lookKeys.compactMap { key in settings[key].map { (key, $0) } })
        if look["visualMode"]?.string != "party" {
            look["partyEffect"] = "shuffle"
            look["extremeMode"] = false
            look["bpm"] = 0
        }
        if ["off", PyValue.none].contains(look["automationPreset"] ?? PyValue.none), look["automationRoutes"]?.truthy != true {
            let quiet: Set = ["automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode"]
            look = PyDict(look.keys.filter { !quiet.contains($0) }.map { ($0, look[$0]!) })
        }
        // A look with lines stays the look it was before there was a choice.
        if settings["lyricDisplay"]?.string == "focus" { for key in WorkspaceRules.focusKeys { if let value = settings[key] { look[key] = value } } }
        let data = try PyValue.dict(look).canonical()
        return (FileIdentity.sha256(of: data), String(decoding: data, as: UTF8.self))
    }

    /// Counts an export and what it showed.
    func record(_ settings: PyValue, effects: [String]) throws {
        let (id, text) = try Self.look(settings)
        var shown: [String] = []
        for effect in effects where !shown.contains(effect) { shown.append(effect) }
        try open { db in
            try run(db, "BEGIN IMMEDIATE")
            do {
                let at = try rows(db, "SELECT strftime('%Y-%m-%dT%H:%M:%SZ', 'now')")[0][0]
                _ = try rows(db, "INSERT INTO looks VALUES (?, ?, 1, ?) ON CONFLICT(id) DO UPDATE SET uses = uses + 1, last_used = excluded.last_used", [id, text, at])
                _ = try rows(db, "INSERT INTO recent (look_id, at, effects) VALUES (?, ?, ?)", [id, at, String(decoding: PyValue.list(shown.map(PyValue.str)).dumped(), as: UTF8.self)])
                for effect in shown { _ = try rows(db, "INSERT INTO effects VALUES (?, 1) ON CONFLICT(effect) DO UPDATE SET uses = uses + 1", [effect]) }
                try run(db, "DELETE FROM recent WHERE id NOT IN (SELECT id FROM recent ORDER BY id DESC LIMIT 30)")
                try run(db, "COMMIT")
            } catch {
                try? run(db, "ROLLBACK")
                throw error
            }
        }
    }

    /// Name a look someone made, exported or not.
    func savePreset(_ name: String?, settings: PyValue) throws {
        let clean = PythonWords.strip(name ?? "")
        guard !clean.isEmpty, clean.unicodeScalars.count <= 48 else { throw Failure(errorDescription: "Enter a preset name up to 48 characters.") }
        let (id, text) = try Self.look(settings)
        try open { db in _ = try rows(db, "INSERT OR IGNORE INTO looks VALUES (?, ?, 0, '')", [id, text]) }
        try savePreset(clean, look: id)
    }

    /// Name a look that was exported before.
    func savePreset(_ name: String?, look: String?) throws {
        let name = PythonWords.strip(name ?? "")
        guard !name.isEmpty, name.unicodeScalars.count <= 48 else { throw Failure(errorDescription: "Enter a preset name up to 48 characters.") }
        try open { db in
            guard let look, try !rows(db, "SELECT 1 FROM looks WHERE id = ?", [look]).isEmpty else {
                throw Failure(errorDescription: "That render look is no longer available.")
            }
            do { _ = try rows(db, "INSERT INTO presets VALUES (?, ?)", [name, look]) } catch {
                guard sqlite3_errcode(db) == SQLITE_CONSTRAINT else { throw error }
                throw Failure(errorDescription: "A preset with that name already exists.")
            }
        }
    }
}
