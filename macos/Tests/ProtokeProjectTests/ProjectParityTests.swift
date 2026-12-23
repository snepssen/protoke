import Foundation
import Testing
@testable import ProtokeProject

/// Parity with the Python studio, recorded by `scripts/project_oracle.py`
/// on the research SSD. Skipped when that oracle is absent (CI, other machines).
enum Oracle {
    /// Set PROTOKE_PROJECT_ORACLE to the oracle.json the script wrote.
    static let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROTOKE_PROJECT_ORACLE"] ?? "")
    static let available = ProcessInfo.processInfo.environment["PROTOKE_PROJECT_ORACLE"] != nil && FileManager.default.fileExists(atPath: url.path)
    static let document: OrderedJSON = available ? try! OrderedJSON.parse(Data(contentsOf: url)) : .null

    static func text(_ value: OrderedJSON) -> String { String(decoding: value.serialized(), as: UTF8.self) }
}

func issues(_ list: [ProjectManifest.Issue]) -> OrderedJSON {
    .array(list.map { .object([("asset", .string($0.asset)), ("status", .string($0.status))]) })
}

func opened(_ value: ProjectManifest.Opened) -> OrderedJSON {
    .object([("assets", .object(ProjectManifest.openedAssets.compactMap { key in value.assets[key].map { (key, .string($0)) } })),
             ("settings", value.settings), ("stems", .array(value.stems))])
}

func companions(_ found: TrackDiscovery.Companions) -> OrderedJSON {
    func optional(_ value: String?) -> OrderedJSON { value.map(OrderedJSON.string) ?? .null }
    var fields: [(String, OrderedJSON)] = [
        ("audio", .string(found.audio)), ("cover", optional(found.cover)), ("lyrics", optional(found.lyrics)),
        ("vocals", optional(found.vocals)),
        ("alternatives", .object(["cover", "lyrics", "vocals"].compactMap { key in
            found.alternatives[key].map { (key, .array($0.map(OrderedJSON.string))) } })),
    ]
    if let direction = found.direction { fields.append(("direction", .string(direction))) }
    if let face = found.face { fields.append(("face", .bool(face))) }
    if let text = found.lyricsText { fields.append(("lyricsText", .string(text))) }
    return .object(fields)
}

/// Compares one native call with the oracle's `{"ok": …}` or `{"error": …}`.
func expectSame(_ expected: OrderedJSON, _ case: String, _ call: () throws -> OrderedJSON) {
    do {
        let actual = try call()
        #expect(expected["ok"] != nil, "\(`case`): native succeeded, Python failed with \(expected["error"]?.text ?? "")")
        if let ok = expected["ok"] { #expect(Oracle.text(actual) == Oracle.text(ok), "\(`case`)") }
    } catch {
        guard let message = expected["error"]?.text else {
            Issue.record("\(`case`): native failed with \(error.localizedDescription), Python succeeded")
            return
        }
        // A JSON syntax error is reported in native words; every other message is the studio's own.
        if expected["type"]?.text != "JSONDecodeError" {
            #expect(error.localizedDescription == message, "\(`case`)")
        }
    }
}

@Suite(.enabled(if: Oracle.available, "project oracle not on this machine"))
struct ProjectParityTests {
    @Test func projectsInspectAndOpenLikePython() throws {
        let projects = try #require(Oracle.document["projects"]?.fields)
        #expect(projects.count >= 60)
        for (path, expected) in projects {
            let manifest = URL(fileURLWithPath: path)
            expectSame(expected["inspect"]!, "inspect \(path)") { issues(try ProjectManifest.inspect(manifest).issues) }
            expectSame(expected["verify"]!, "verify \(path)") { issues(try ProjectManifest.inspect(manifest, verify: true).issues) }
            expectSame(expected["open"]!, "open \(path)") { opened(try ProjectManifest.openTrack(manifest)) }
        }
    }

    @Test func discoveryMatchesStudioAssets() throws {
        let tracks = try #require(Oracle.document["discovery"]?.fields)
        for (audio, expected) in tracks {
            expectSame(expected, "assets \(audio)") { companions(try TrackDiscovery.assets(for: audio)) }
        }
    }

    @Test func folderScansMatch() throws {
        for (folder, expected) in try #require(Oracle.document["scans"]?.fields) {
            expectSame(expected, "scan \(folder)") { .array(try TrackDiscovery.scanFolder(folder).paths.map(OrderedJSON.string)) }
        }
    }

    @Test func canonicalStemsMatch() throws {
        for (name, expected) in try #require(Oracle.document["canonicalStems"]?.fields) {
            #expect(TrackDiscovery.canonicalStem(name) == expected.text, "\(name)")
        }
    }

    @Test func floatsAreSpelledLikePython() throws {
        for (spelling, value) in try #require(Oracle.document["reprs"]?.fields) {
            #expect(OrderedJSON.pythonRepr(value.double!) == spelling)
        }
    }

    /// Every sidecar Python writes byte-for-byte reproducibly is reproduced byte-for-byte here.
    @Test func savedJSONRoundTripsByteForByte() throws {
        let files = try #require(Oracle.document["roundtrip"]?.fields)
        var checked = 0
        for (path, reproducible) in files where reproducible == .bool(true) {
            let raw = try Data(contentsOf: URL(fileURLWithPath: path))
            #expect(try OrderedJSON.parse(raw).serialized() == raw, "\(path)")
            checked += 1
        }
        #expect(checked >= 100)
    }
}
