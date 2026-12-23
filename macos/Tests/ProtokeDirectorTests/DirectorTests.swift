import Foundation
import ProtokeNumerics
import XCTest
@testable import ProtokeDirector

final class PythonSemanticsTests: XCTestCase {
    func testRandomMatchesCPython() {
        // random.Random("7:elegant:high").randrange(3), then randrange(10) ×4,
        // and random.Random(5).random(), recorded from CPython 3.13.
        var rng = PythonRandom(seed: "7:elegant:high")
        XCTAssertEqual([rng.randrange(3), rng.randrange(10), rng.randrange(10), rng.randrange(10), rng.randrange(10)],
                       PythonFixtures.stringDraws)
        var numeric = PythonRandom(seed: 5)
        XCTAssertEqual(numeric.random(), PythonFixtures.numericRandom)
    }

    func testRoundingFollowsPython() {
        XCTAssertEqual(pyRound(2.675, 2), 2.67)     // binary value is below the tie
        XCTAssertEqual(pyRound(0.125, 2), 0.12)     // exact tie goes to even
        XCTAssertEqual(pyRound(0.375, 2), 0.38)
        XCTAssertEqual(pyRoundInt(2.5), 2)
        XCTAssertEqual(pyRoundInt(3.5), 4)
        XCTAssertEqual(pyRound(-0.00001, 3).sign, .minus)
    }

    func testDictionaryKeepsPositionOnReassignment() {
        var d = PyDict([("a", 1), ("b", 2)])
        d["a"] = 3
        d["c"] = 4
        XCTAssertEqual(d.keys, ["a", "b", "c"])
        XCTAssertEqual(String(decoding: PyValue.dict(d).dumped(), as: UTF8.self), #"{"a": 3, "b": 2, "c": 4}"#)
    }

    func testCanonicalJSONMatchesPythonIdentity() throws {
        let value: PyValue = .dict(PyDict([("é", 1.0), ("a", [true, .none, 0.1, 1e-7, "\u{1F600}"])]))
        XCTAssertEqual(String(decoding: try value.canonical(), as: UTF8.self),
                       #"{"a":[true,null,0.1,1e-07,"\ud83d\ude00"],"\u00e9":1.0}"#)
        XCTAssertThrowsError(try PyValue.dict(PyDict([("x", .float(.nan))])).canonical())
    }

    func testMinMaxReturnTheOriginalNumber() {
        XCTAssertEqual(pyMin(.float(1.05), .int(1)), .int(1))
        XCTAssertEqual(pyMin(.float(0.62), .int(1)), .float(0.62))
        XCTAssertEqual(pyMin(.float(1.0), .int(1)), .float(1.0))
    }
}

final class DirectorBehaviourTests: XCTestCase {
    func structure(sections: Int = 4) -> PyDict {
        let grid = 0.02, count = 3000
        var list: [PyValue] = []
        for i in 0..<sections {
            let start = Double(i) * 15, end = Double(i + 1) * 15
            list.append(.dict(PyDict([("start", .float(start)), ("end", .float(end)), ("label", .str(i % 2 == 0 ? "A" : "B")),
                                      ("energy", .float(0.3 + 0.1 * Double(i))), ("tags", .dict(PyDict([(i == 2 ? "drop" : "flow", true)]))),
                                      ("novelty", 0.5), ("rhythmicConfidence", 0.6), ("bpm", 120.0)])))
        }
        return PyDict([("duration", 60.0), ("grid", .float(grid)), ("tempo", .dict(PyDict([("bpm", 120.0)]))),
                       ("sections", .list(list)),
                       ("channels", .dict(PyDict([("energy", .list(Array(repeating: 0.5, count: count))),
                                                  ("vocalActivity", .list(Array(repeating: 0.0, count: count)))]))),
                       ("provenance", .dict(PyDict([("sources", ["master"])])))])
    }

    func testSameSeedReproducesAndNewSeedVaries() throws {
        let inputs = try DirectorInputs.fromAnalysis(structure: structure(), words: [])
        var c = Director.Controls()
        c.seed = 11
        let a = try Director.plan26(inputs, c), b = try Director.plan26(inputs, c)
        XCTAssertEqual(PyValue.dict(a).dumped(), PyValue.dict(b).dumped())
        let looks = Set((1...12).map { seed -> String in
            c.seed = seed
            let p = try! Director.plan26(inputs, c)
            return String(decoding: (p["scenes"] ?? .none).dumped(), as: UTF8.self)
        })
        XCTAssertGreaterThan(looks.count, 1)
    }

    func testUnknownIntensityIsRefused() throws {
        let inputs = try DirectorInputs.fromAnalysis(structure: structure(), words: [])
        var c = Director.Controls()
        c.intensity = "extreme"
        XCTAssertThrowsError(try Director.plan26(inputs, c))
    }

    func testPaletteLockKeepsThePreviousLook() throws {
        let inputs = try DirectorInputs.fromAnalysis(structure: structure(), words: [])
        var c = Director.Controls()
        c.seed = 3
        let first = try Director.plan26(inputs, c)
        c.seed = 4
        c.locks = ["palette"]
        let locked = try Director.plan26(inputs, c, previous: first)
        XCTAssertEqual(locked["palette"], first["palette"])
        XCTAssertEqual(locked["typography"], first["typography"])
    }

    func testArtworkModeNeverPlacesAFace() {
        let settings = PyDict([("compositionMode", "artwork"), ("face", true)])
        let layout = Director.compositionLayout(settings, artwork: .none, hasWords: true, width: 1920, height: 1080, hasArtwork: true)
        XCTAssertEqual(layout["visor"], PyValue.none)
        XCTAssertEqual(layout["artFrame"], [0.0, 0.0, 1.0, 1.0])
        XCTAssertEqual(layout["lineCount"], 2)
    }
}

enum PythonFixtures {
    static let stringDraws = [0, 2, 8, 5, 4]
    static let numericRandom = 0.6229016948897019
}
