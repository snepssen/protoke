import Foundation
import ProtokeComposition
import Testing

@Suite struct PerformanceScoreTests {
    private let score = PerformanceScore(rate: 60, count: 4, seed: 5, tracks: ["wave": [-1, 0, 0.5, 1], "distance": [0, 100, 200, 300], "level": [2, 2, 2, 2]],
                                         events: ["hits": [SIMD4(0.5, 1, 0, 0), SIMD4(1.5, 2, 1, 0)]])

    @Test func keepsItsCurvesAndEvents() throws {
        let read = try PerformanceScore(score.data())
        #expect(read.tracks["distance"] == [0, 100, 200, 300] && read.tracks["level"] == [2, 2, 2, 2])
        #expect(zip(read.tracks["wave"]!, score.tracks["wave"]!).allSatisfy { abs($0 - $1) < 0.0001 })
        #expect(read.events == score.events && read.seed == 5)
        // Saving what was read gives the same bytes, so a project does not change by being opened.
        #expect(read.data() == score.data())
    }

    @Test func answersBetweenSamplesAndAfterTheLast() {
        #expect(abs(score.value("distance", at: 8_333) - 50) < 0.01)
        #expect(score.value("distance", at: 60_000_000) == 300)
        #expect(score.value("distance", at: -5) == 0 && score.value("nothing", at: 0) == 0)
        #expect(score.latest("hits", at: 1.6, count: 24).map(\.y) == [2, 1])
        #expect(score.latest("hits", at: 1.6, count: 1).map(\.y) == [2] && score.latest("hits", at: 0.4, count: 24).isEmpty)
    }

    @Test func refusesWhatIsCutShort() throws {
        var text = String(decoding: score.data(), as: UTF8.self)
        text = text.replacingOccurrences(of: "\"count\":4", with: "\"count\":4000")
        #expect(throws: (any Error).self) { try PerformanceScore(Data(text.utf8)) }
        #expect(throws: (any Error).self) { try PerformanceScore(Data("{}".utf8)) }
    }

    @Test func aStageBelongsToVersionTwo() throws {
        func composition(_ version: Int, stage: Bool) throws -> Composition {
            let colours = "[" + [String](repeating: "[1,1,1]", count: 24).joined(separator: ",") + "]"
            let part = stage ? #","stage":{"score":"a.json","effects":[{"effect":"bloom"}],"colours":\#(colours)}"# : ""
            return try JSONDecoder().decode(Composition.self, from: Data(#"{"version":\#(version),"width":1920,"height":1080,"frameRate":{"numerator":60,"denominator":1},"duration":1000000,"seed":1,"layers":[{"kind":"solid"}]\#(part)}"#.utf8))
        }
        try composition(1, stage: false).validate()
        try composition(2, stage: true).validate()
        // An older renderer must refuse a stage instead of leaving it out.
        #expect(throws: (any Error).self) { try composition(1, stage: true).validate() }
        #expect(throws: (any Error).self) { try composition(2, stage: false).validate() }
    }
}
