import Foundation
import ProtokeDirector
import ProtokeProject

/// The performed timing kept beside a song in `NAME.performance.json`, and
/// what it was made from (`performance_timing.py`). Corrections made by hand
/// belong to exactly these words, so a song keeps them unless its own words,
/// lyrics or recording changed.
enum SavedPerformance {
    static let analysis = 1, version = 2

    static func sidecar(_ audio: String, _ suffix: String) -> String { PythonPath.replacingSuffix(audio, with: suffix) }
    static func read(_ audio: String) -> PyDict { readTable(sidecar(audio, ".performance.json")) }
    static func sum(_ parts: PyValue) -> String { FileIdentity.sha256(of: parts.dumpedSorted()) }

    /// The recording, the voice and the words an analysis starts from.
    static func inputs(_ audio: String, _ stem: String?, _ raw: [Word], _ lyrics: String, _ baseline: [Word]) throws -> [PyValue] {
        [.int(analysis), .str(try FileIdentity.known(audio)), try stem.map { .str(try FileIdentity.known($0)) } ?? .none, .dict(content(raw, lyrics, baseline))]
    }
    static func content(_ raw: [Word], _ lyrics: String, _ baseline: [Word]) -> PyDict {
        PyDict([("lyrics", .str(lyrics)), ("transcript", .list(raw.map(PyValue.dict))), ("baseline", .list(baseline.map(PyValue.dict)))])
    }

    /// Whether the saved performance came from exactly these words.
    static func isMade(from audio: String, _ stem: String?, _ raw: [Word], _ lyrics: String, _ baseline: [Word]) throws -> Bool {
        let saved = read(audio)
        guard saved["version"]?.number == Double(version), saved.flag("lines"), let made = saved["inputSignature"]?.string, !made.isEmpty,
              saved["audioSHA256"]?.string == (try FileIdentity.known(audio)) else { return false }
        return made == sum(.list(try inputs(audio, stem, raw, lyrics, baseline)))
    }

    static func hasEvidence(_ audio: String) -> Bool { read(audio)["evidence"] == .bool(true) }

    /// Adds facts to the saved performance. The file is written only when one changes.
    static func mark(_ audio: String, _ value: inout PyDict, _ facts: [(String, PyValue)]) throws {
        guard value.flag("lines"), facts.contains(where: { !(value[$0.0] ?? .none).equals($0.1) }) else { return }
        for (key, fact) in facts { value[key] = fact }
        try writeAtomically(PyValue.dict(value).dumped(), toPath: sidecar(audio, ".performance.json"))
    }

    /// Music-aware words with what they were made from. The analysis cache knows files by path
    /// and program, so it does not survive a move or an update. This does.
    static func refinement(_ audio: String, _ raw: [Word], _ lyrics: String, _ words: [Word]) throws -> PyDict {
        let made: PyValue = [.str(try FileIdentity.known(audio)), .list(raw.map { [$0["text"]!, $0["start"]!, $0["end"]!] }), .str(lyrics)]
        return PyDict([("from", .str(FileIdentity.sha256(of: made.dumpedASCII()))), ("words", .list(words.map(PyValue.dict)))])
    }

    static func refined(_ audio: String, _ raw: [Word], _ lyrics: String) throws -> PyDict? {
        guard let kept = read(audio)["refined"]?.dictValue, kept.flag("words"), kept["from"] == (try refinement(audio, raw, lyrics, []))["from"] else { return nil }
        return kept
    }

    /// Whether an opened project still has the recognised words and lyrics it was saved with.
    /// - project: the checksums of its files by their names in the manifest.
    static func isAsSaved(_ audio: String, _ project: [String: String], transcript: String?, lyrics: String?, pasted: Bool) throws -> Bool {
        let saved = read(audio)
        guard saved["version"]?.number == Double(version), saved.flag("lines"), !saved.flag("refined"), saved["audioSHA256"]?.string == (try FileIdentity.known(audio)) else { return false }
        let paste = sidecar(audio, ".written-lyrics.json"), written = project["timing.written-lyrics.json"]
        let now = TrackDiscovery.isFile(paste) ? try FileIdentity.known(paste) : nil
        if written != now, written != nil || readTable(paste).flag("text") { return false }
        guard let transcript, project["timing.words.json"] == (try FileIdentity.known(transcript)) else { return false }
        return try pasted || project["lyrics"] == lyrics.map { try FileIdentity.known($0) }
    }

    /// The performance with every word of the lyrics in its place (`WrittenWords`), or nil when it already has them.
    /// - edits: the file with this performance's hand timing, which keeps following its words.
    /// - observed: the recogniser's own words, when they are not saved with it.
    static func restored(_ value: PyDict, written: [String]?, edits: String, report given: PyDict? = nil, observed: [Word]? = nil) -> PyDict? {
        guard let written, !written.isEmpty, value["written"] == nil, let rows = value["lines"]?.listValue, !rows.isEmpty else { return nil }
        let words = rows.flatMap { $0.listValue?.compactMap(\.dictValue) ?? [] }, source = FileIdentity.sha256(of: value["lines"]!.dumpedSorted())
        let saved = readTable(edits), report = given ?? value["report"]?.string.map { readTable($0) } ?? PyDict()
        var edited = Set((saved["kept"]?.listValue ?? []).compactMap(\.integer))
        if saved["source"]?.string == source { edited.formUnion((saved["edits"]?.dictValue?.keys ?? []).compactMap { Int($0) }) }
        let found = WrittenWords.restore(words, written: written, events: report["performance"]?["events"]?.listValue ?? [], rate: report["sampleRate"]?.number ?? 16_000, edited: edited,
                                         observed: observed ?? value["refined"]?["words"]?.listValue?.compactMap(\.dictValue) ?? [])
        let now = found.lines.flatMap { $0 }
        // A song whose words were right keeps its lines too.
        guard given != nil || now.count != words.count || !zip(now, words).allSatisfy({ same($0.text, $1.text) }) else { return nil }
        var result = value, summary = value["summary"]?.dictValue ?? PyDict()
        summary["unresolved"] = found.summary["untimed"]!
        for (name, status) in [("provisional", "timingStatus"), ("repeated", "kind"), ("added", "kind")] { summary[name] = .int(now.count { $0[status]?.string == name }) }
        summary["lyrics"] = .dict(found.summary)
        result["lines"] = PerformedTiming.value(found.lines)
        result["summary"] = .dict(summary)
        result["written"] = .int(WrittenWords.version)
        let kept = edited.filter { found.places[$0].map { now[$0]["kind"]?.string == "observation" } ?? false }.sorted()
        result["earlier"] = .dict(PyDict([("source", .str(source)), ("places", .dict(PyDict(found.places.sorted { $0.key < $1.key }.map { (String($0.key), .int($0.value)) }))),
                                          ("kept", .list(kept.map(PyValue.int)))]))
        return result
    }

    /// How many words carry measured sounds, for the stage record.
    static func sounds(_ lines: PyValue?) -> [(String, PyValue)] {
        let words = (lines?.listValue ?? []).flatMap { $0.listValue ?? [] }
        return [("words", .int(words.count)), ("wordsWithSounds", .int(words.count { $0["acousticPhones"]?.truthy ?? false }))]
    }
}
