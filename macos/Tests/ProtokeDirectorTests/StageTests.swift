import Foundation
import Testing
@testable import ProtokeDirector

/// What a scene made by today's director does to the picture, read from the finished recipe.
struct StageTests {
    private func music() -> PyDict {
        let grid = 0.05, count = 1200
        var sections: [PyValue] = [], events: [PyValue] = []
        for (i, (tag, energy)) in [("quiet", 0.2), ("flow", 0.5), ("drop", 0.95), ("flow", 0.6)].enumerated() {
            sections.append(.dict(PyDict([("start", .float(Double(i) * 15)), ("end", .float(Double(i + 1) * 15)), ("label", .str(i == 0 ? "A" : "B")), ("energy", .float(energy)),
                                          ("tags", .dict(PyDict([(tag, true)]))), ("novelty", 0.5), ("rhythmicConfidence", 0.8), ("bpm", 120.0)])))
        }
        for i in 0..<120 { events.append(.dict(PyDict([("time", .float(Double(i) * 0.5)), ("kind", .str(i % 4 == 0 ? "downbeat" : "beat")), ("confidence", 0.9)]))) }
        let level = (0..<count).map { i in PyValue.float([0.2, 0.5, 0.95, 0.6][min(3, Int(Double(i) * grid / 15))]) }
        let pulse = (0..<count).map { PyValue.float($0 % 10 == 0 ? 1 : 0) }
        return PyDict([("duration", 60.0), ("grid", .float(grid)), ("tempo", .dict(PyDict([("bpm", 120.0)]))), ("sections", .list(sections)), ("events", .list(events)),
                       ("channels", .dict(PyDict([("energy", .list(level)), ("bass", .list(level)), ("drums", .list(level)), ("brightness", .list(level)), ("tension", .list(level)),
                                                  ("beatPulse", .list(pulse)), ("downbeatPulse", .list(pulse))])))])
    }

    private struct Scene {
        let plan: PyDict, layers: [PyValue], signals: [String: PyValue]
        func spread(_ name: String) -> Double {
            let points: [PyValue] = signals[name]?["values"]?.listValue ?? []
            let values: [Double] = points.isEmpty ? [0] : points.compactMap { $0["value"]?.number }
            return values.max()! - values.min()!
        }
        func value(_ curve: PyValue?, _ time: Double) -> Double {
            let points = (curve?.listValue ?? []).map { ($0["time"]!.number! / 1e6, $0["value"]!.number!) }
            guard let first = points.first, let last = points.last else { return 0 }
            if time <= first.0 { return first.1 }
            for (a, b) in zip(points, points.dropFirst()) where time <= b.0 { return a.1 + (b.1 - a.1) * (time - a.0) / (b.0 - a.0) }
            return last.1
        }
        func moved(_ layer: PyValue, _ name: String, _ time: Double) -> Double {
            (layer["routes"]?.listValue ?? []).filter { $0["parameter"]?.string == name }.reduce(0) { $0 + $1["amount"]!.number! * value(signals[$1["signal"]!.string!]!["values"], time) }
        }
    }

    private func scene(_ profile: String, _ intensity: String, _ aesthetic: String = "wild", creativity: String = "high", generation: String = "e54", mode: String = "artwork",
                       artwork: PyValue = .none, treatment: String = "depth", more: [(String, PyValue)] = []) throws -> Scene {
        let hasArt = artwork.truthy
        let controls = PyDict([("intensity", .str(intensity)), ("creativity", .str(creativity)), ("aesthetic", .str(aesthetic)), ("seed", 7), ("profile", .str(profile)), ("artwork", .str(treatment)),
                               ("pitch", "subtle"), ("generation", .str(generation)), ("reducedFlashing", false), ("width", 1920), ("height", 1080)] + more)
        let answer = try DirectorRequest.run(.dict(PyDict([
            ("structure", .dict(music())), ("words", .list([])), ("artwork", artwork), ("character", .dict(PyDict())), ("native", .dict(PyDict())),
            ("identity", .dict(PyDict([("master", "x"), ("cover", hasArt ? "c" : .none), ("stems", .list([])), ("words", "w")]))), ("controls", .dict(controls)),
            ("composition", .dict(PyDict([("settings", .dict(PyDict([("compositionMode", .str(mode))]))), ("hasArtwork", .bool(hasArt))]))), ("previous", .none), ("still", false)])))
        let plan = answer["plan"]!.dictValue!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try DirectorCompiler.compile(.init(plan: plan, structure: answer["structure"]!.dictValue!, cover: hasArt ? "/cover.png" : nil, artwork: artwork, acoustic: false,
                                                      cache: folder.path, duration: 60.0))
        return Scene(plan: plan, layers: made.layers, signals: Dictionary(uniqueKeysWithValues: made.signals.map { ($0["id"]!.string!, $0) }))
    }

    @Test func earlierScenesHaveNoStage() throws {
        let old = try scene("party", "maximum", generation: "e27")
        #expect(old.plan["stage"] == nil && old.plan["version"] != 3 && old.signals["stage.x"] == nil)
    }

    @Test func eachProfileIsLivelierThanTheLast() throws {
        let gentle = try scene("gentle", "low", "lovely", creativity: "moderate"), film = try scene("cinematic", "moderate", "elegant", creativity: "moderate"), party = try scene("party", "maximum")
        for signal in ["stage.x", "stage.near"] {
            #expect(gentle.spread(signal) > 0 && film.spread(signal) > 1.5 * gentle.spread(signal) && party.spread(signal) > 2 * film.spread(signal), "\(signal)")
        }
        // Beams of light belong to the lively profiles.
        func beams(_ s: Scene) -> Double { s.plan["stage"]?["beams"]?.number ?? 0 }
        #expect(beams(gentle) == 0 && beams(party) > beams(film))
        // A quiet passage of the liveliest profile is quiet.
        let calm = (0..<200).map { abs(party.value(party.signals["stage.x"]!["values"], 2 + Double($0) * 0.05)) }.max()!
        let loud = (0..<200).map { abs(party.value(party.signals["stage.x"]!["values"], 32 + Double($0) * 0.05)) }.max()!
        #expect(loud > 2.5 * calm)
    }

    @Test func intensityIsHeard() throws {
        let sizes = try ["low", "moderate", "high", "maximum"].map { try scene("party", $0).spread("stage.x") }
        #expect(sizes == sizes.sorted() && sizes[3] > 2 * sizes[0])
    }

    @Test func reducedMotionStandsStillAndReducedFlashingStaysDim() throws {
        let still = try scene("party", "maximum", more: [("reducedMotion", true)]), dim = try scene("party", "maximum", more: [("reducedFlashing", true)]), full = try scene("party", "maximum")
        #expect(still.signals["stage.x"] == nil && !still.layers.contains { $0["kind"]?.string == "particles" })
        func brightness(_ s: Scene) -> Double { s.layers.flatMap { $0["routes"]?.listValue ?? [] }.filter { $0["parameter"]?.string == "exposure" }.compactMap { $0["amount"]?.number }.max() ?? 0 }
        #expect(brightness(dim) <= 0.06 && brightness(full) > 4 * brightness(dim))
    }

    /// Lettering at the picture's very edge stays in the frame at every moment, in one piece with the picture.
    @Test func letteringNeverLeavesTheFrame() throws {
        let corners = [(0.01, 0.01), (0.99, 0.01), (0.99, 0.985), (0.01, 0.985)]
        let text = PyValue.list([.list(corners.map { .list([.float($0.0), .float($0.1)]) })])
        for (known, polygons) in [(true, text), (false, .list([]))] {
            let art = PyValue.dict(PyDict([("source", .dict(PyDict([("width", 1920), ("height", 1080)]))),
                                           ("protection", .dict(PyDict([("plate", "/cover.png"), ("overlay", "/text.png"), ("text", polygons), ("searched", .bool(known))])))]))
            let party = try scene("party", "maximum", artwork: art)
            let pictures = party.layers.filter { ["/cover.png", "/text.png"].contains($0["asset"]?.string) }
            #expect(pictures.count == 2 && pictures[0]["routes"] == pictures[1]["routes"])
            #expect(!pictures.contains { ($0["routes"]?.listValue ?? []).contains { ["distortion", "blur"].contains($0["parameter"]?.string) } })
            var furthest = 0.0, travelled = 0.0
            for step in 0..<1800 {
                let time = Double(step) / 30, scale = 1 + party.moved(pictures[0], "scale", time), turn = party.moved(pictures[0], "rotation", time)
                let x = party.moved(pictures[0], "x", time), y = party.moved(pictures[0], "y", time)
                travelled = max(travelled, abs(x))
                for (u, v) in corners {
                    let across = (u - 0.5) * scale * 16 / 9, down = (v - 0.5) * scale
                    furthest = max(furthest, abs((across * cos(turn) - down * sin(turn)) * 9 / 16 + x), abs(across * sin(turn) + down * cos(turn) + y))
                }
            }
            #expect(furthest <= 0.5 && travelled > 0.008, "\(furthest) \(travelled)")
        }
    }
}
