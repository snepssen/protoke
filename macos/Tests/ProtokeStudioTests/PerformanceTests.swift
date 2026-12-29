import Foundation
import ProtokeComposition
import ProtokeDirector
import ProtokeNumerics
import Testing
@testable import ProtokeStudio

private func row(_ pairs: (String, PyValue)...) -> PyValue { .dict(PyDict(pairs)) }

@Suite struct PerformanceTests {
    /// A song of steady beats that gets louder half way, with the stems a test asks for.
    private func evidence(seconds: Double = 48, tempo: Double = 120, stems roles: [String] = [], beats: Bool = true, offset: Int = 0) -> ScoreEvidence {
        let step = 0.02, count = Int(seconds / step), beat = 60 / tempo
        func curve(_ body: (Double) -> Double) -> [Double] { (0..<count).map { body(Double($0) * step) } }
        func level(_ time: Double) -> Double { (time < seconds / 2 ? 0.08 : 0.3) * (0.7 + 0.3 * exp(-6 * time.truncatingRemainder(dividingBy: beat))) }
        func share(_ part: Double) -> [Double] { curve { level($0) * part } }
        func onsets(_ size: Double) -> [Double] { curve { $0.truncatingRemainder(dividingBy: beat) < 0.02 ? size : 0.01 } }
        let values: [String: [Double]] = ["rms": share(1), "sub": share(0.4), "bass": share(0.5), "mid": share(0.6), "highMid": share(0.3), "flux": onsets(0.5), "bassFlux": onsets(0.4), "trebleFlux": onsets(0.01)]
        let master = ScoreEvidence.Source(id: "master", role: "master", path: "/none", offset: 0, values: values)
        let own = roles.enumerated().map { i, role -> ScoreEvidence.Source in
            let speed = 0.7 + Double(i) * 0.3, wave = curve { (time: Double) -> Double in level(time) * (0.5 + 0.5 * sin(time * speed)) }
            return ScoreEvidence.Source(id: role, role: role, path: "/none", offset: offset, values: ["rms": wave])
        }
        let times = beats ? stride(from: 0.0, to: seconds, by: beat).map { $0 } : []
        let local: PyValue = beats ? [row(("time", 4), ("confidence", 1.0)), row(("time", .float(seconds - 4)), ("confidence", 1.0))] : []
        let happenings = times.map { row(("kind", "beat"), ("time", .float($0))) }
        let flat = [PyValue](repeating: 0.0, count: Int(seconds * 20))
        let calm = row(("start", 0.0), ("end", .float(seconds / 2)), ("tags", row())), loud = row(("start", .float(seconds / 2)), ("end", .float(seconds)), ("tags", row(("drop", 1.0))))
        let structure = PyDict([("grid", 0.05), ("tempo", row(("bpm", .float(tempo)), ("local", local))), ("events", .list(happenings)), ("channels", row(("tension", .list(flat)))), ("sections", [calm, loud])])
        return ScoreEvidence(step: step, sources: [master] + own, structure: structure, words: [], entrances: [])
    }

    private func plan(_ look: String = "auto", lead: [String] = ["ribbons", "towers"], change: [(String, PyValue)] = []) -> PyDict {
        let colours = PyValue.list([PyValue](repeating: [0.5, 0.5, 0.5], count: 18))
        let scenes = lead.enumerated().map { i, name -> PyValue in
            let gains = row(("ribbons", name == "ribbons" ? 1.0 : 0.0), ("towers", 0.0))
            let stage = row(("lead", .str(name)), ("gains", gains), ("strips", 6), ("shift", 0.0), ("colours", .int(i)), ("sky", 1.0), ("dance", "automatic"))
            return row(("start", .float(Double(i) * 24)), ("stage", stage))
        }
        let own: [(String, PyValue)] = [("version", 1), ("look", .str(look)), ("tier", "full"), ("move", 1.0), ("light", 1.0), ("reduced", false), ("banks", ["master", "master"]), ("colours", .list([colours, colours]))]
        var performance = PyDict(own)
        for (key, value) in change { performance[key] = value }
        return PyDict([("seed", 3768), ("scenes", .list(scenes)), ("performance", .dict(performance))])
    }
    private var room: PerformanceStage.Room { get throws { .init(visor: [0.5, 0.34, 0.62], lyrics: (0.72, 0.9), format: try VideoFormat.named("landscape")) } }

    // MARK: Curves

    @Test func aSpringCarriesItsSpeedToANewGoal() {
        let values = ScoreNumbers.spring([Double](repeating: 0, count: 10) + [Double](repeating: 1, count: 20) + [Double](repeating: 0, count: 90), 5)
        let speed = zip(values.dropFirst(), values).map { $0 - $1 }
        // No jump of the speed where the goal turns back.
        #expect(zip(speed.dropFirst(), speed).allSatisfy { abs($0 - $1) < 0.0072 })
        #expect(values.max()! < 1 && values.last! < 0.05)
    }

    @Test func theDanceLandsOnTheBeat() {
        for beat in 0..<8 { #expect(Choreography.landed(Double(beat)) == Double(beat)) }
        #expect(zip(stride(from: 0.0, to: 3, by: 0.01), stride(from: 0.01, to: 3.01, by: 0.01)).allSatisfy { Choreography.landed($0) < Choreography.landed($1) })
        // Two beats make a step above 150, and only well below that one does again.
        #expect(Choreography.steps([0, 1, 2, 3], [0.5, 0.5, 0.5, 0.5], [1, 1, 1, 1]) == [0, 1, 2, 3])
        #expect(Choreography.steps([0, 1, 2, 3], [0.36, 0.41, 0.41, 0.5], [1, 1, 1, 1]) == [0, 0.5, 1, 1.5])
        // An unsure beat changes nothing.
        #expect(Choreography.steps([0, 1], [0.3, 0.3], [0.1, 0.1]) == [0, 1])
    }

    @Test func theFigureEightReachesItsFourCorners() {
        let moves = Choreography(ScoreSignals(evidence(), seconds: 48, ffmpeg: nil), styles: { _ in .infinity }), from = 32 * 60
        let corners = stride(from: from, to: from + 240, by: 30).map { (moves.x[$0] > 0, moves.y[$0] > 0) }
        #expect(Set(corners.map { "\($0)" }).count == 4)
        #expect(moves.x.map(abs).max()! <= 0.0711 && moves.y.map(abs).max()! <= 0.0491)
    }

    @Test func withoutABeatTheHeadRests() {
        let moves = Choreography(ScoreSignals(evidence(beats: false), seconds: 48, ffmpeg: nil))
        #expect(moves.x.allSatisfy { $0 == 0 } && moves.roll.allSatisfy { $0 == 0 })
        let still = Choreography(ScoreSignals(evidence(), seconds: 48, ffmpeg: nil), styles: { _ in .still })
        #expect(still.x.map(abs).max()! < 1e-9)
    }

    @Test func aQuietSongMovesAsMuchAsALoudOne() {
        let loud = evidence(stems: ["bass", "synth"])
        func quieter(_ source: ScoreEvidence.Source) -> ScoreEvidence.Source { .init(id: source.id, role: source.role, path: source.path, offset: 0, values: source.values.mapValues { $0.map { $0 * 0.05 } }) }
        let quiet = ScoreEvidence(step: loud.step, sources: [quieter(loud.master)] + loud.stems.map(quieter), structure: loud.structure, words: [], entrances: [])
        let a = Choreography(ScoreSignals(loud, seconds: 48, ffmpeg: nil)), b = Choreography(ScoreSignals(quiet, seconds: 48, ffmpeg: nil))
        #expect(zip(a.x, b.x).allSatisfy { abs($0 - $1) < 0.004 })
    }

    // MARK: Score

    @Test func theSameSongGivesTheSameBytes() throws {
        let evidence = evidence(stems: ["bass", "synth", "guitar"])
        func made() throws -> PerformanceStage { try PerformanceStage(plan: plan(), evidence: evidence, seconds: 48, room: room, artwork: nil, ffmpeg: nil) }
        let first = try made(), second = try made()
        #expect(first.score.data() == second.score.data() && first.effects == second.effects)
        // And a project gives it back as it was, but not for another plan.
        let saved = first.saved("key")
        #expect(PerformanceStage(saved: saved, key: "key")?.score.data() == first.score.data())
        #expect(PerformanceStage(saved: saved, key: "other") == nil && PerformanceStage(saved: .none, key: "key") == nil)
    }

    @Test func stripsBelongToTheInstrumentsThatPlay() throws {
        func strips(_ roles: [String]) throws -> Int { try PerformanceStage(plan: plan(), evidence: evidence(stems: roles), seconds: 48, room: room, artwork: nil, ffmpeg: nil).effects.count { $0["effect"] == "ribbons" } }
        #expect(try strips(["bass", "synth", "guitar", "vocals"]) == 4)
        // One stem is joined by the low and the high end of the mix. Without any there is one strip for all of it, and those two.
        #expect(try strips(["vocals"]) == 3 && strips([]) == 3)
        #expect(try strips(["bass", "synth", "guitar", "vocals", "strings", "piano", "brass"]) == 6)
        // Drums and effects lead no strip.
        #expect(try strips(["drums", "effects"]) == 3)
    }

    @Test func theCharacterStaysInThePictureAndOffTheLyrics() throws {
        let format = try VideoFormat.named("landscape")
        #expect(PerformanceStage.Room(visor: [0.5, 0.34, 0.62], lyrics: (0.72, 0.9), format: format).limit(1) == 1)
        let close = PerformanceStage.Room(visor: [0.5, 0.34, 0.62], lyrics: (0.52, 0.9), format: format).limit(1.6)
        #expect(close < 0.35 && close >= 0)
        #expect(PerformanceStage.Room(visor: [0.9, 0.34, 0.62], lyrics: nil, format: format).limit(1) == 0)
        // Lettering beside it narrows the dance; on top of it the head nearly rests; far away it changes nothing.
        func over(_ box: [Double]) -> Double { PerformanceStage.Room(visor: [0.735, 0.34, 0.52], lyrics: nil, format: format, letters: [box]).limit(1) }
        #expect(over([0.1, 0.02, 0.3, 0.1]) == over([0, 0, 0.01, 0.01]))
        #expect(over([0.5, 0.05, 0.75, 0.3]) == 0.25)
        #expect(over([0.1, 0.2, 0.52, 0.5]) < over([0.1, 0.02, 0.3, 0.1]))
        #expect(PerformanceStage.Room(visor: nil, lyrics: nil, format: format).limit(1) == 0)
    }

    @Test func reducedMotionLeavesLittle() throws {
        let evidence = evidence(stems: ["bass", "synth", "guitar"])
        func travel(_ reduced: Bool) throws -> (Float, Int) {
            let made = try PerformanceStage(plan: plan(change: [("reduced", .bool(reduced))]), evidence: evidence, seconds: 48, room: room, artwork: nil, ffmpeg: nil), x = made.score.tracks["dance.x"]!
            return (x.max()! - x.min()!, made.score.events.values.reduce(0) { $0 + $1.count })
        }
        let full = try travel(false), calm = try travel(true)
        #expect(calm.0 < full.0 * 0.35 && calm.1 == 0)
    }

    @Test func theBarsAreConstantsOfTheRecipe() throws {
        let score = PerformanceScore(rate: 60, count: 2, seed: 1, tracks: [:], events: [:]).data(), bank = row(("effect", "towers"), ("values", row(("side", 0.0))), ("tracks", row()))
        let made = PerformanceStage(saved: row(("schema", .str(PerformanceScore.schema)), ("key", "k"), ("effects", [bank]), ("banks", ["master"]), ("score", .str(String(decoding: score, as: UTF8.self)))), key: "k")!
        func values(_ settings: PyDict) -> PyValue? { PerformanceStage.recipe(made, plan: plan(), score: "/s", artwork: nil, settings: settings)["effects"]?.listValue?.first?["values"] }
        #expect(values(PyDict())?["barHeight"]?.number == 0.48 && values(PyDict())?["maxReach"]?.number == 0.351 && values(PyDict())?["side"]?.number == 0)
        #expect(values(PyDict([("directorBarHeight", 1.24), ("directorBarReach", 9.0)]))?["barHeight"]?.number == 1.24)
        #expect(values(PyDict([("directorBarHeight", 1.24), ("directorBarReach", 9.0)]))?["maxReach"]?.number == 1.5)
    }

    // MARK: Pictures

    @Test func distancesAreExact() {
        let size = ArtworkAnalysis.Size(width: 9, height: 7), mask = (0..<63).map { $0 != 31 }
        let found = StageArtwork.distances(mask, size)
        for i in found.indices {
            let x = Double(i % 9 - 4), y = Double(i / 9 - 3)
            #expect(abs(found[i] - (x * x + y * y).squareRoot()) < 1e-9)
        }
    }

    @Test func partsThatTouchAreOne() {
        let size = ArtworkAnalysis.Size(width: 5, height: 3), rows = ["##..#", "#...#", "..#.."].joined()
        #expect(StageArtwork.components(rows.map { $0 == "#" }, size).counts.sorted() == [1, 2, 3])
    }
}
