import Foundation
import ProtokeBackend
import ProtokeCore
import ProtokeProject
import ProtokeStudio

/// What a window written in Swift does with the shared libraries itself. One in another language asks for it here,
/// so that the rules stay in one place.
actor WindowRequests {
    private var songs = SongImport()

    func answer(_ request: String, _ body: StudioSettings, client: StudioClient) async throws -> OrderedJSON {
        switch request {
        case "open":
            switch try songs.open((body["paths"]?.array ?? []).compactMap(\.text).map { Paths.normalised($0) }) {
            case .songs(let found): return .object([("songs", try json(JSONValue.array(found.map(\.input)), adding: found.map(\.alternatives)))])
            case .unclear(let paths, let found):
                return .object([("songs", try json(JSONValue.array(found.map(\.input)), adding: found.map(\.alternatives))), ("unclear", .array(paths.map(OrderedJSON.string)))])
            case .missing(let manifest, let files): return .object([("manifest", .string(manifest.path)), ("missing", Self.list(files))])
            }
        case "import-plan":
            var plan: ImportPlan
            let paths = (body["paths"]?.array ?? []).compactMap(\.text).map { Paths.normalised($0) }
            if let given = body["plan"] {
                plan = try JSONDecoder().decode(ImportPlan.self, from: JSONEncoder().encode(given))
                if !paths.isEmpty { plan = try await client.importPlan(plan, adding: paths) }
                if let together = body["together"]?.flag { plan = try await client.importPlan(plan, together: together) }
                if let file = body["file"]?.text {
                    if let role = body["role"]?.text { plan.assign(file, role: role) }
                    if let song = body["song"]?.text { plan.move(file, to: song) }
                }
            } else {
                plan = try await client.importPlan(paths, mode: .init(rawValue: body["mode"]?.text ?? "") ?? .single, source: .init(rawValue: body["source"]?.text ?? "") ?? .master)
            }
            return .object([
                ("plan", try OrderedJSON.parse(JSONEncoder().encode(plan))), ("canImport", .bool(plan.canImport)), ("problems", .array(plan.problems.map(OrderedJSON.string))),
                ("songs", .array(plan.songs.map { .object([("name", .string($0)), ("notes", .array(plan.notes($0).map(OrderedJSON.string)))]) })),
            ])
        case "import-songs":
            guard let given = body["plan"] else { throw StudioAPI.Failure.request("Choose files to import.") }
            let found = try await client.importSongs(JSONDecoder().decode(ImportPlan.self, from: JSONEncoder().encode(given)))
            return .object([("songs", try json(JSONValue.array(found.map { song in
                var fields = song.input.fields ?? [:]
                fields["notes"] = .array(song.notes.map(JSONValue.string))
                return .object(fields)
            }), adding: found.map(\.alternatives)))])
        case "locate":
            guard let manifest = body["manifest"]?.text, let asset = body["asset"]?.text, let file = body["file"]?.text else { throw StudioAPI.Failure.request("Choose a file.") }
            return .object([("missing", Self.list(try ProjectRelink.locate(asset, at: Paths.normalised(file), in: URL(fileURLWithPath: Paths.normalised(manifest)))))])
        case "rules":
            let keys = [("redraw", WorkspaceRules.liveLookKeys + WorkspaceRules.visorKeys), ("redirect", WorkspaceRules.directionKeys),
                        ("director", WorkspaceRules.directorKeys + WorkspaceRules.compositionKeys + WorkspaceRules.visorKeys), ("song", WorkspaceRules.songKeys)]
            return .object(keys.map { ($0, .array($1.map(OrderedJSON.string))) } + [
                ("stemRoles", .array(ImportPlan.roles.map { .array([.string($0.id), .string($0.title)]) })),
                ("effects", .array(DirectorEffect.all.map { effect in .object([("id", effect.id), ("title", effect.title), ("about", effect.about), ("strength", effect.strength)].map { ($0, OrderedJSON.string($1)) }) })),
                ("palettes", .array(StudioPalette.names.map(OrderedJSON.string))),
                ("status", .object(Self.statuses.map { ($0, .string(AnalysisStage(stage: "", title: "", status: $0).statusText)) })),
                ("fellShort", .array(Self.statuses.filter { AnalysisStage(stage: "", title: "", status: $0).fellShort }.map(OrderedJSON.string))),
            ])
        case "palette":
            var settings = body["settings"]?.fields ?? [:]
            if let name = body["name"]?.text { StudioPalette.select(name, in: &settings) }
            if let vary = body["vary"]?.flag { StudioPalette.updateSwatches(in: &settings, random: vary) }
            return .object([("settings", try json(.object(settings))), ("equaliser", .array(StudioPalette.equaliserColours(settings).map(OrderedJSON.string)))])
        case "director-profile":
            var settings = body["settings"]?.fields ?? [:]
            WorkspaceRules.applyDirectorProfile(body["name"]?.text ?? "", to: &settings)
            return try json(.object(settings))
        case "opened":
            // The window is drawn. A check that started it reads here who did the work so far.
            StudioSession.report(client)
            return .object([])
        default: throw StudioAPI.Failure.request("Unknown request.")
        }
    }

    private static let statuses = ["succeeded", "reused", "disabled", "kept", "not-needed", "fallback", "model-absent", "model-incompatible", "runtime-absent",
                                   "runtime-incompatible", "qualification-mismatch", "failed", "ready", "not-included"]

    private static func list(_ files: [ProjectRelink.Missing]) -> OrderedJSON {
        .array(files.map { .object([("id", .string($0.id)), ("title", .string($0.title)), ("name", .string($0.name)), ("changed", .bool($0.isChanged))]) })
    }

    private func json(_ value: JSONValue, adding alternatives: [[String: [String]]?] = []) throws -> OrderedJSON {
        var value = value
        if !alternatives.isEmpty, let rows = value.array {
            value = .array(zip(rows, alternatives).map { row, files in
                var fields = row.fields ?? [:]
                fields["alternatives"] = .object((files ?? [:]).mapValues(JSONValue.strings))
                return .object(fields)
            })
        }
        return try OrderedJSON.parse(JSONEncoder().encode(value))
    }
}
