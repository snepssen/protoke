import XCTest
@testable import ProtokeRecognition

final class SectionTokensTests: XCTestCase {
    private func token(_ id: Int, _ start: Double, _ duration: Double = 0.08, _ text: String = " a") -> HeardToken {
        HeardToken(id: id, text: text, start: start, duration: duration)
    }

    func testSectionsOverlapAndCoverTheSong() {
        XCTAssertEqual(SectionTokens.ranges(count: 60, length: 60, overlap: 8, minimum: 1), [0..<60])
        XCTAssertEqual(SectionTokens.ranges(count: 61, length: 60, overlap: 8, minimum: 1), [0..<60, 52..<61])
        XCTAssertEqual(SectionTokens.ranges(count: 105, length: 60, overlap: 8, minimum: 3), [0..<60, 52..<105])
        XCTAssertEqual(SectionTokens.ranges(count: 2, length: 60, overlap: 8, minimum: 3), [])
    }

    func testSharedWordsAreKeptOnce() {
        let a = [token(1, 0), token(2, 50), token(3, 55), token(4, 58)]
        let b = [token(2, 50.08), token(3, 55), token(4, 58), token(5, 61)]
        XCTAssertEqual(SectionTokens.join(a, b, overlap: 8).map(\.id), [1, 2, 3, 4, 5])
    }

    func testTheFullerSideFillsAGapBetweenMatches() {
        let a = (0..<6).map { token($0, 50 + Double($0)) }
        let b = [token(0, 50), token(1, 51), token(90, 51.4), token(91, 51.6), token(92, 52.5), token(3, 53), token(7, 60)]
        XCTAssertEqual(SectionTokens.join(a, b, overlap: 8).map(\.id), [0, 1, 90, 91, 92, 3, 7])
    }

    func testNothingInCommonIsCutInTheMiddle() {
        let a = [token(1, 50), token(2, 58)], b = [token(3, 52), token(4, 60)]
        // The middle of 58.08 and 52 is 55.04.
        XCTAssertEqual(SectionTokens.join(a, b, overlap: 8).map(\.id), [1, 4])
    }

    func testEmptySectionsAndSilence() {
        XCTAssertEqual(SectionTokens.join([], [token(1, 0)], overlap: 8).map(\.id), [1])
        XCTAssertEqual(SectionTokens.join([token(1, 0)], [], overlap: 8).map(\.id), [1])
        XCTAssertEqual(SectionTokens.words([]), [])
    }

    func testPiecesBecomeWords() {
        XCTAssertEqual(SectionTokens.text("\u{2581}the"), " the")
        XCTAssertEqual(SectionTokens.text("\u{2581}."), ".")
        let words = SectionTokens.words([token(1, 1, 0.08, " roc"), token(2, 1.08, 0.16, "ket"), token(3, 1.4, 0, "."), token(4, 2, 0, " go")])
        XCTAssertEqual(words.map(\.text), ["rocket.", "go"])
        XCTAssertEqual(words[0].end, 1.4, accuracy: 1e-9)
        XCTAssertEqual(words[1].end, 2.04, accuracy: 1e-9)
    }
}
