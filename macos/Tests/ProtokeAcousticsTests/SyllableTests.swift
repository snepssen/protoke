#if os(macOS)
import Foundation
import Testing
@testable import ProtokeAcoustics

@Suite struct SyllableTests {
    /// A syllable file belongs to one set of sound models and must be refused beside any other.
    @Test func aSyllableFileIsTiedToItsSoundModels() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("syllable-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func write(_ span: String, trees: Int = 80, feature: Int = 13) throws {
            let tree = "{\"left\":[1,-1,-1],\"right\":[2,-1,-1],\"feature\":[\(feature),-2,-2],\"threshold\":[0.5,-2,-2],\"probability\":[0.5,0,1]}"
            let forest = "[" + [String](repeating: tree, count: trees).joined(separator: ",") + "]"
            try Data("{\"schema\":\"protoke.e36.syllable/1\",\"start\":0.35,\"end\":0.4,\"low\":0.16,\"apartMs\":50,\"span\":\(span),\"model\":\"abc\",\"starts\":\(forest),\"ends\":\(forest)}".utf8).write(to: file)
        }
        try write("[-10,10,30]")
        #expect(try PilotSyllables.load(file, ownership: "abc").span == [-10, 10, 30])
        #expect(throws: (any Error).self) { try PilotSyllables.load(file, ownership: "other") }
        try write("[10,-10,30]"); #expect(throws: (any Error).self) { try PilotSyllables.load(file, ownership: "abc") }
        try write("[-10,10,30]", trees: 3); #expect(throws: (any Error).self) { try PilotSyllables.load(file, ownership: "abc") }
        try write("[-10,10,30]", feature: 23); #expect(throws: (any Error).self) { try PilotSyllables.load(file, ownership: "abc") }
    }
}
#endif
