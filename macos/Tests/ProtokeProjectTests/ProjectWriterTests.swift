import Foundation
import Testing
@testable import ProtokeProject

/// Saving and relinking. `scripts/project_save_oracle.py` compares the files with Python's.
struct ProjectWriterTests {
    private func song(_ name: String) throws -> (folder: URL, audio: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = folder.path + "/" + name
        try writeAtomically(Data("master".utf8), toPath: audio)
        return (folder, audio)
    }

    private func request(_ audio: String, _ destination: String, stems: [OrderedJSON] = [], packed: Bool = true) -> OrderedJSON {
        .object([("destination", .string(destination)), ("packed", .bool(packed)),
                 ("settings", .object([("font", .string("Georgia")), ("outputDir", .string("/private"))])),
                 ("prepared", .object([("audio", .string(audio))])), ("stems", .array(stems))])
    }

    @Test func namesKeepTheirSpelling() throws {
        let composed = "Z\u{00F3}\u{0142}"
        let (folder, audio) = try song(composed + ".wav")
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = try ProjectWriter.create(request(audio, folder.path + "/Out"))
        let entry = try #require(FileManager.default.enumerator(atPath: folder.path + "/Out")?.compactMap { $0 as? String }.first { $0.hasSuffix(".wav") })
        #expect(Array(entry.utf8) == Array((composed + ".wav").utf8))
        let opened = try ProjectManifest.openTrack(manifest)
        #expect(opened.settings == .object([("font", .string("Georgia"))]))
        #expect(try ProjectManifest.inspect(manifest, verify: true).issues.isEmpty)
    }

    @Test func aFailedSaveLeavesNothing() throws {
        let (folder, audio) = try song("Song.wav")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bad = OrderedJSON.object([("id", .string("not allowed")), ("role", .string("drums")), ("path", .string(audio))])
        #expect(throws: ProjectManifest.Failure.self) { try ProjectWriter.create(request(audio, folder.path + "/Out", stems: [bad])) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Song.wav"])
    }

    @Test func anExistingFolderIsNeverTouched() throws {
        let (folder, audio) = try song("Song.wav")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(atPath: folder.path + "/Out", withIntermediateDirectories: false)
        #expect(throws: ProjectManifest.Failure.self) { try ProjectWriter.create(request(audio, folder.path + "/Out")) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path + "/Out").isEmpty)
    }

    @Test func relinkingTakesOnlyTheOriginal() throws {
        let (folder, audio) = try song("Song.wav")
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = try ProjectWriter.create(request(audio, folder.path + "/Out", packed: false))
        let moved = folder.path + "/Moved.wav"
        try FileManager.default.moveItem(atPath: audio, toPath: moved)
        try writeAtomically(Data("other".utf8), toPath: folder.path + "/Other.wav")
        #expect(throws: ProjectManifest.Failure.self) { try ProjectWriter.relink(manifest, asset: "master", to: folder.path + "/Other.wav") }
        try ProjectWriter.relink(manifest, asset: "master", to: moved)
        #expect(try ProjectManifest.openTrack(manifest).assets["master"] == ProjectManifest.realPath(moved))
    }

    @Test func aMovedSongIsFoundWithEverythingBesideIt() throws {
        let (folder, audio) = try song("Zażółć.wav")
        defer { try? FileManager.default.removeItem(at: folder) }
        try writeAtomically(Data("[]".utf8), toPath: folder.path + "/Zażółć.words.json")
        let stem = OrderedJSON.object([("id", .string("drums")), ("role", .string("drums")), ("path", .string(folder.path + "/drums.wav"))])
        try writeAtomically(Data("drums".utf8), toPath: folder.path + "/drums.wav")
        let manifest = try ProjectWriter.create(request(audio, folder.path + "/Out", stems: [stem], packed: false))
        #expect(try ProjectRelink.missing(in: manifest).isEmpty)
        // Moved to another folder, and the timing corrected there.
        let moved = folder.path + "/Elsewhere"
        try FileManager.default.createDirectory(atPath: moved, withIntermediateDirectories: false)
        for name in ["Zażółć.wav", "Zażółć.words.json", "drums.wav"] { try FileManager.default.moveItem(atPath: folder.path + "/" + name, toPath: moved + "/" + name) }
        try writeAtomically(Data("[1]".utf8), toPath: moved + "/Zażółć.words.json")
        #expect(try ProjectRelink.missing(in: manifest).count == 3)
        #expect(throws: ProjectManifest.Failure.self) { try ProjectRelink.locate("master", at: moved + "/drums.wav", in: manifest) }
        #expect(try ProjectRelink.missing(in: manifest).count == 3)
        #expect(try ProjectRelink.locate("master", at: moved + "/Zażółć.wav", in: manifest).isEmpty)
        #expect(try ProjectManifest.openTrack(manifest).assets["master"] == ProjectManifest.realPath(moved + "/Zażółć.wav"))
        #expect(try String(contentsOfFile: moved + "/Zażółć.words.json", encoding: .utf8) == "[1]")
    }

    @Test func aPortableProjectTakesACopyBack() throws {
        let (folder, audio) = try song("Song.wav")
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = try ProjectWriter.create(request(audio, folder.path + "/Out"))
        let inside = try #require(ProjectManifest.openTrack(manifest).assets["master"])
        try FileManager.default.removeItem(atPath: inside)
        #expect(try ProjectRelink.missing(in: manifest).map(\.title) == ["Song"])
        #expect(try ProjectRelink.locate("master", at: audio, in: manifest).isEmpty)
        #expect(FileManager.default.fileExists(atPath: audio) && FileManager.default.fileExists(atPath: inside))
    }
}
