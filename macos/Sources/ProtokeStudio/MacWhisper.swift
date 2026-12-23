#if os(macOS)
import Foundation
import ProtokeDirector
import ProtokeProject
import SQLite3

/// MacWhisper's `mw` command as a recogniser (`transcribe/macwhisper.py`).
/// It is another program of the user's: Protoke starts it only when it is
/// chosen, or when no recogniser of its own can run.
struct MacWhisper: Sendable {
    static let defaultCommand = "mw transcribe --persist \"{input}\""
    let template: String, environment: [String: String]?
    /// Where MacWhisper keeps its sessions.
    var database = NSHomeDirectory() + "/Library/Application Support/MacWhisper/Database/main.sqlite"

    private typealias Failure = PreparedState.Unsupported

    /// The command as a shell would split it. The recording's name is put in afterwards, so nothing in it can split.
    static func arguments(_ template: String, input: String) throws -> [String] {
        var words: [String] = [], word = "", isWord = false, quote: Character?, escaped = false
        for c in template {
            if escaped {
                if quote == "\"", c != "\"", c != "\\" { word.append("\\") }
                word.append(c)
                escaped = false
            } else if c == "\\", quote != "'" { (escaped, isWord) = (true, true) }
            else if let open = quote { if c == open { quote = nil } else { word.append(c) } }
            else if c == "\"" || c == "'" { (quote, isWord) = (c, true) }
            else if c.isWhitespace { if isWord { words.append(word) }; (word, isWord) = ("", false) }
            else { word.append(c); isWord = true }
        }
        guard quote == nil, !escaped else { throw Failure("The MacWhisper command has a quotation mark that is never closed.") }
        if isWord { words.append(word) }
        guard !words.isEmpty else { throw Failure("The MacWhisper command is empty.") }
        return words.map { $0.replacingOccurrences(of: "{input}", with: input) }
    }

    func words(_ audio: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [Word] {
        let command = try Self.arguments(template.stripped.isEmpty ? Self.defaultCommand : template, input: audio)
        let last = LastLines()
        // `env` finds the program in the folders Protoke looks in.
        let answer = try await LineTool(["/usr/bin/env"] + command, environment: environment).run { line in
            last.add(line)
            if let match = line.range(of: "[0-9]{1,3}\\s*%", options: .regularExpression), let percent = Double(line[match].prefix { $0.isNumber }) { progress(min(percent, 100) / 100) }
        }
        guard answer.status != 127 else { throw Failure("The mw command-line tool was not found. Install it from MacWhisper’s Advanced settings, or choose Automatic.") }
        guard answer.status == 0 else { throw Failure("MacWhisper stopped (code \(answer.status))." + (last.text.isEmpty ? "" : " " + last.text)) }
        // A changed command may print word-timed JSON itself.
        if let printed = try? Transcript.read(PyValue.parse(answer.output)).words, !printed.isEmpty { return printed }
        let words = try Self.saved(for: audio, in: database)
        guard !words.isEmpty else {
            throw Failure("MacWhisper finished, but its library has no word timing for this song. The command needs --persist, and the chosen model must support word timestamps.")
        }
        return words
    }

    /// Word timing of the newest session made from a file of this name. The library is only read.
    static func saved(for audio: String, in database: String) throws -> [Word] {
        guard TrackDiscovery.isFile(database) else { return [] }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        let failure = Failure("MacWhisper’s library could not be read.")
        guard sqlite3_open_v2(database, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw failure }
        sqlite3_busy_timeout(handle, 10_000)
        func rows<T>(_ sql: String, _ values: [String], _ read: (OpaquePointer) -> T) throws -> [T] {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
            for (index, value) in values.enumerated() { sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            var found: [T] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: found.append(read(statement))
                case SQLITE_DONE: return found
                default: throw failure
                }
            }
        }
        func text(_ row: OpaquePointer, _ column: Int32) -> String? { sqlite3_column_text(row, column).map { String(cString: $0) } }
        let name = (audio as NSString).lastPathComponent, stem = PythonText.splitExtension(name).stem, kind = String(PythonText.suffix(name).dropFirst())
        let newest = "AND dateDeleted IS NULL ORDER BY dateCreated DESC LIMIT 1"
        // Its ids are blobs or numbers. Asking for the lines in the same question leaves them as they are.
        func lines(_ session: String, _ values: [String]) throws -> [Word] {
            try rows("SELECT start, \"end\", text, wordsJson FROM transcriptline WHERE sessionId = (\(session)) ORDER BY COALESCE(orderIndex, start), start", values) { row -> [Word] in
                func word(_ text: String, _ start: Double, _ end: Double) -> Word { PyDict([("text", .str(text)), ("start", .float(start / 1000)), ("end", .float(end / 1000))]) }
                if let words = text(row, 3).flatMap({ try? PyValue.parse(Data($0.utf8)) })?.listValue, !words.isEmpty {
                    return words.map { word($0["text"]?.string ?? "", $0["startTime"]?.number ?? 0, $0["endTime"]?.number ?? 0) }
                }
                guard let line = text(row, 2)?.stripped, !line.isEmpty else { return [] }
                return [word(line, sqlite3_column_double(row, 0), sqlite3_column_double(row, 1))]
            }.flatMap { $0 }
        }
        let exact = "SELECT id FROM session WHERE originalFilename = ? AND (originalExtension = ? OR originalExtension IS NULL) \(newest)", named = "SELECT id FROM session WHERE originalFilename = ? \(newest)"
        let isThere = try !rows(exact, [stem, kind], { _ in true }).isEmpty
        return Recogniser.normalised(try (isThere ? lines(exact, [stem, kind]) : lines(named, [stem])).map(PyValue.dict))
    }

    /// The end of what the tool said, for its failure.
    private final class LastLines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { if !line.stripped.isEmpty { lines = lines.suffix(2) + [line.stripped] } } }
        var text: String { lock.withLock { lines.joined(separator: " / ") } }
    }
}
#endif
