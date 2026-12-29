import Foundation
import ProtokeDirector

/// `protoke song` with `"do": "score"`: the curves of a performance for measurements that are given,
/// so that `research/e58/score58.py` can hold them against the research they come from.
enum ScoreRequests {
    static func answer(_ request: PyValue, _ context: StudioContext, raw: (String) -> [Float]) throws -> PyValue {
        if let picture = request["picture"]?.string {
            // What the stage makes of a picture, on its own.
            guard let cache = request["cache"]?.string, let ffmpeg = context.ffmpeg else { throw PreparedState.Unsupported("Name a folder.") }
            let format = try VideoFormat.named(request["format"]?.string ?? "landscape"), begun = Date()
            let art = try ArtworkAnalysis.analyse(picture, identity: try Composer.artworkIdentity(picture), cache: cache + "/artwork", ffmpeg: ffmpeg, finder: request["finder"]?.string)
            let layout = Director.compositionLayout(PyDict([("compositionMode", "artwork")]), artwork: art, hasWords: true, width: Double(format.width), height: Double(format.height), hasArtwork: true), middle = Date()
            let made = try StageArtwork.make(art, cover: picture, layout: layout, format: format, cache: cache + "/director", ffmpeg: ffmpeg)
            return .dict(PyDict([("report", .str((made.files.art as NSString).deletingLastPathComponent + "/stage.json")), ("frame", layout["artFrame"] ?? .none), ("text", art["protection"]?["text"] ?? .none), ("analysis", .float(middle.timeIntervalSince(begun))),
                                 ("stage", .float(Date().timeIntervalSince(middle)))]))
        }
        guard let folder = request["folder"]?.string, let step = request["stepUs"]?.number, let rows = request["sources"]?.listValue, let end = request["end"]?.number,
              let structure = request["structure"]?.string.flatMap({ FileManager.default.contents(atPath: $0) }).flatMap({ try? PyValue.parse($0) })?.dictValue else { throw PreparedState.Unsupported("Name the measurements.") }
        let sources = rows.map { row in
            ScoreEvidence.Source(id: row["id"]!.string!, role: row["role"]!.string!, path: row["path"]!.string!, offset: row["offsetUs"]?.integer ?? 0,
                                 values: Dictionary(uniqueKeysWithValues: row["features"]!.listValue!.map { name in (name.string!, raw("\(folder)/\(row["id"]!.string!).\(name.string!).f32").map(Double.init)) }))
        }
        let words = (request["words"]?.listValue ?? []).map { (start: $0.listValue![0].number!, end: $0.listValue![1].number!) }
        var seconds = PyDict(), begun = Date()
        func lap(_ name: String) { seconds[name] = .float(Date().timeIntervalSince(begun)); begun = Date() }
        let evidence = ScoreEvidence(step: step / 1e6, sources: sources, structure: structure, words: words, entrances: (request["entrances"]?.listValue ?? []).compactMap(\.number))
        lap("evidence")
        let signals = ScoreSignals(evidence, seconds: end, ffmpeg: context.ffmpeg), reduced = request["reduced"]?.truthy ?? false
        lap("signals")
        var tracks: ScoreInstruments.Tracks = ["energy": signals.energy, "fullness": signals.fullness, "tension": signals.tension, "confidence": signals.confidence, "pitch": signals.pitch, "beat": signals.beat, "phrase": signals.phrase()]
        for (group, values) in signals.levels { tracks["level.\(group.rawValue)"] = values }
        let dance = Choreography(signals, reduced: reduced)
        for (name, values) in [("dx", dance.x), ("dy", dance.y), ("roll", dance.roll), ("look", dance.turn), ("lift", dance.lift), ("size", dance.size), ("light", dance.light)] { tracks["dance.\(name)"] = values }
        lap("choreography")
        var events = PyDict([("accents", .list(signals.accents.map { [.float($0.time), .float($0.strength), .int($0.kind.rawValue), .int($0.isRight ? 1 : 0)] })), ("sounds", .list(signals.sounds.map(PyValue.float)))])
        let lanes = ScoreInstruments.cast(signals)
        for (i, ribbon) in ScoreInstruments.ribbons(signals, lanes, reduced: reduced).enumerated() {
            for (name, values) in ribbon.tracks { tracks["ribbon\(i).\(name)"] = values }
            events["ribbon\(i)"] = .list(ribbon.events.map { event in .list((0..<4).map { .float(Double(event[$0])) }) })
        }
        lap("ribbons")
        for (i, choice) in (request["banks"]?.listValue ?? []).compactMap(\.string).enumerated() {
            let heights = try ScoreInstruments.heights(signals, ScoreInstruments.sources(choice, evidence).sources, ffmpeg: context.ffmpeg)
            for (name, values) in ScoreInstruments.bank(signals, heights, isRight: i == 1, reduced: reduced) { tracks["bank\(i).\(name)"] = values }
        }
        lap("banks")
        for (name, values) in tracks { try values.map(Float.init).withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: "\(folder)/swift.\(name).f32")) }
        return .dict(PyDict([("tracks", .list(tracks.keys.sorted().map(PyValue.str))), ("events", .dict(events)), ("ribbons", .list(lanes.map { .str($0.id) })), ("seconds", .dict(seconds)), ("lag", .list(evidence.lag.map(PyValue.float)))]))
    }
}
