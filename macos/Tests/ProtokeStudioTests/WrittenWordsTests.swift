import Foundation
import Testing
@testable import ProtokeDirector
@testable import ProtokeStudio

/// Supplied lyrics keep their words whatever was recognised.
@Suite struct WrittenWordsTests {
    private func heard(_ text: String, from: Double = 1, step: Double = 0.4) -> [Word] {
        text.split(separator: " ").enumerated().map { index, text in
            PyDict([("text", .str(String(text))), ("start", .float(from + Double(index) * step)), ("end", .float(from + Double(index) * step + step * 0.9)), ("kind", "observation"), ("timingStatus", "provisional")])
        }
    }
    private func text(_ result: WrittenWords.Result) -> [String] { result.lines.map { $0.map(\.text).joined(separator: " ") } }

    @Test func aWordHeardWronglyKeepsItsSpellingAndTheHeardTime() throws {
        let result = WrittenWords.restore(heard("bound in the hive that they peeled"), written: ["bound in the hide that they peeled"])
        #expect(text(result) == ["bound in the hide that they peeled"])
        let word = result.lines[0][3]
        #expect(abs(word.start - 2.2) < 1e-9 && word.reliable && word["heard"] == "hive" && word["timingStatus"] == "provisional")
        #expect(result.lines[0][2]["heard"] == nil && result.unwritten.isEmpty)
    }

    @Test func theOnlyWordBetweenTheSameNeighboursIsThatWord() {
        #expect(text(WrittenWords.restore(heard("a pair of you shoes"), written: ["a pair of used shoes"])) == ["a pair of used shoes"])
        #expect(text(WrittenWords.restore(heard("Ghosts in ties"), written: ["goats in ties"])) == ["goats in ties"])
    }

    @Test func joinedAndNumberWordsAreTakenApartInsideTheirMeasuredEdges() {
        let result = WrittenWords.restore(heard("the overtimevein, titled The32. again"), written: ["the overtime vein", "titled Th th thirty two again"])
        #expect(text(result) == ["the overtime vein", "titled Th th thirty two again"])
        let parts = result.lines[0][1...]
        #expect(parts.allSatisfy { $0.reliable && $0["timingStatus"] == "provisional" } && abs(parts.first!.start - 1.4) < 1e-9 && abs(parts.last!.end - 1.76) < 1e-9)
    }

    @Test func aLineHeardTogetherWithTheWordBeforeItIsNotLost() {
        let kept = heard("one more year Again who knew"), written = ["one more year", "Th th thirty two", "again who knew"]
        #expect(WrittenWords.restore(kept, written: written).omitted == ["Th th thirty two"])
        let result = WrittenWords.restore(kept, written: written, observed: heard("one more year.32! Again, who knew?"))
        #expect(text(result) == written && result.omitted.isEmpty && result.unwritten.isEmpty)
        let shared = [result.lines[0][2]] + result.lines[1]
        #expect(shared.allSatisfy { $0.reliable && $0["timingStatus"] == "provisional" && $0["heard"] == "year.32!" } && abs(shared.first!.start - 1.8) < 1e-9 && abs(shared.last!.end - 2.16) < 1e-9)
        // What the lyrics do not go on with changes nothing.
        #expect(text(WrittenWords.restore(kept, written: ["one more year", "again who knew"], observed: heard("one more year.32! Again, who knew?"))) == ["one more year", "again who knew"])
    }

    @Test func aWordNobodyHeardIsReadButNotTimed() {
        let result = WrittenWords.restore(heard("on the red line"), written: ["on the dotted red line"])
        #expect(text(result) == ["on the dotted red line"])
        #expect(!result.lines[0][2].reliable && result.lines[0][2]["timingStatus"] == "unresolved" && result.summary["untimed"] == 1)
    }

    @Test func aLineWithoutRoomIsReportedNotShown() {
        let result = WrittenWords.restore(heard("one two three four five six"), written: ["one two three", "never sung at all here", "four five six"])
        #expect(text(result) == ["one two three", "four five six"] && result.omitted == ["never sung at all here"])
    }

    @Test func aRepeatedPhraseStaysAndOtherWordsAreOnlyReported() {
        let result = WrittenWords.restore(heard("serve it with gin it with gin mumble hey"), written: ["serve it with gin", "hey"])
        #expect(text(result) == ["serve it with gin", "it with gin", "hey"], "\(text(result)) \(result.unwritten.map(\.text))")
        #expect(result.unwritten.map(\.text) == ["mumble"])
    }

    @Test func handTimingFollowsItsWord() {
        let words = heard("well bound in the hive that")
        let result = WrittenWords.restore(words, written: ["bound in the hide that"], edited: [0, 4])
        let flat = result.lines.flatMap { $0 }
        #expect(flat[result.places[4]!].text == "hide" && flat[result.places[0]!].text == "well")
        #expect(result.places.allSatisfy { flat[$0.value].start == words[$0.key].start })
    }

    @Test func wrongLyricsAreNoticed() {
        let result = WrittenWords.restore(heard("some entirely different song about boats and rivers"), written: ["quarterly target skin crack vertebrae", "birthday candles unfortunate cabal pour gin", "zebra"])
        #expect(WrittenWords.isDoubtful(.dict(result.summary)))
        #expect(Set(result.lines.flatMap { $0 }.map(\.text)).isDisjoint(with: ["boats", "rivers"]))
    }
}
