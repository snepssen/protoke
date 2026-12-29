import CPlatform
import XCTest
@testable import ProtokeProject

/// The rules for Windows are tried everywhere: they only look at the text.
final class PathsTests: XCTestCase {
    func testWindowsSpellings() {
        XCTAssertEqual(Paths.normalised("C:\\Songs\\Zoë\\One.wav", windows: true), "C:/Songs/Zoë/One.wav")
        XCTAssertEqual(Paths.normalised("\\\\?\\C:\\Songs", windows: true), "C:/Songs")
        XCTAssertEqual(Paths.normalised("\\\\?\\UNC\\server\\share\\a", windows: true), "//server/share/a")
        XCTAssertEqual(Paths.normalised("a\\b", windows: false), "a\\b")
        XCTAssertEqual(Paths.program("ffmpeg", windows: true), "ffmpeg.exe")
        XCTAssertEqual(Paths.program("ffmpeg", windows: false), "ffmpeg")
        XCTAssertEqual(Paths.list("C:\\Tools;\"D:\\More Tools\"", windows: true), ["C:/Tools", "D:/More Tools"])
        XCTAssertEqual(Paths.list("/usr/bin:/bin", windows: false), ["/usr/bin", "/bin"])
    }

    func testWindowsRoots() {
        XCTAssertEqual(Paths.root("c:/songs", windows: true), "C:/")
        XCTAssertEqual(Paths.root("//server/share/songs", windows: true), "//server/share/")
        for relative in ["songs/a.wav", "c:a.wav", "/songs", "//server", ""] { XCTAssertNil(Paths.root(relative, windows: true), relative) }
        XCTAssertEqual(Paths.root("/songs", windows: false), "/")
        XCTAssertNil(Paths.root("C:/songs", windows: false))
        XCTAssertEqual(ProjectManifest.purePath("C:/songs//./a.wav", windows: true), "C:/songs/a.wav")
        XCTAssertEqual(ProjectManifest.purePath("//a/b/", windows: false), "//a/b")
    }

    /// A result has to be a file of its own once the temporary one is gone, and never replaces another.
    func testANewFileStaysAndReplacesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Łukasz żółć \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("résultat 音.json")
        try writeNew(Data("one".utf8), to: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("one".utf8))
        XCTAssertThrowsError(try writeNew(Data("two".utf8), to: file))
        XCTAssertEqual(try Data(contentsOf: file), Data("one".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        XCTAssertThrowsError(try writeNew(Data(), to: folder.appendingPathComponent("nowhere/a.json")))
    }

    func testInside() {
        XCTAssertTrue(Paths.isInside("C:/Songs/A/b.wav", "c:/songs", windows: true))
        XCTAssertFalse(Paths.isInside("C:/Songs2/b.wav", "C:/Songs", windows: true))
        XCTAssertTrue(Paths.isInside("C:/b.wav", "C:/", windows: true))
        XCTAssertFalse(Paths.isInside("/Songs/b.wav", "/songs", windows: false))
        XCTAssertTrue(Paths.isInside("/a", "/", windows: false))
    }

    func testResolvesOnWindows() {
        func resolve(_ path: String, _ links: [String: String] = [:]) -> String {
            ProjectManifest.resolve(path, from: "D:\\Work", windows: true) { links[$0] }
        }
        XCTAssertEqual(resolve("C:/Songs/../Art/./a.png"), "C:/Art/a.png")
        XCTAssertEqual(resolve("a.wav"), "D:/Work/a.wav")
        XCTAssertEqual(resolve("C:/../../a"), "C:/a")
        XCTAssertEqual(resolve("//server/share/x/../y"), "//server/share/y")
        XCTAssertEqual(resolve("C:/Songs/a.wav", ["C:/Songs": "E:\\Music"]), "E:/Music/a.wav")
        XCTAssertEqual(resolve("C:/Songs/a.wav", ["C:/Songs": "Other"]), "C:/Other/a.wav")
        XCTAssertEqual(resolve("C:/loop", ["C:/loop": "loop"]), "C:/loop")
    }

    func testFilesAndLocks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-Zoë-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appendingPathComponent("één.txt").path, two = folder.appendingPathComponent("two.txt").path
        XCTAssertEqual(protoke_create(one, 1, 0o644), 0)
        XCTAssertEqual(protoke_create(one, 1, 0o644), EEXIST)
        XCTAssertEqual(protoke_link(one, one), EEXIST)
        XCTAssertEqual(protoke_rename(folder.appendingPathComponent("absent").path, two), ENOENT)
        try Data("abc".utf8).write(to: URL(fileURLWithPath: two))
        XCTAssertEqual(protoke_rename(two, one), 0)
        var info = ProtokeFile()
        XCTAssertEqual(protoke_file(one, 1, &info), 0)
        XCTAssertEqual(info.size, 3)
        XCTAssertEqual(info.kind, 1)
        XCTAssertEqual(Double(info.modified) / 1e9, Date().timeIntervalSince1970, accuracy: 60)
        XCTAssertEqual(protoke_file(folder.path, 1, &info), 0)
        XCTAssertEqual(info.kind, 2)
        XCTAssertEqual(protoke_file(two, 1, &info), ENOENT)
        XCTAssertNotEqual(protoke_can_read(one), 0)
        XCTAssertEqual(protoke_lock(two, 0, 0), -3)
        let lock = protoke_lock(two, 0, 1)
        XCTAssertGreaterThanOrEqual(lock, 0)
        XCTAssertEqual(protoke_lock(two, 0, 1), -1)
        protoke_unlock(lock)
        let again = protoke_lock(two, 0, 0)
        XCTAssertGreaterThanOrEqual(again, 0)
        protoke_unlock(again)
        XCTAssertEqual(protoke_remove(two), 0)
        XCTAssertNil(protoke_library(two, nil))
    }
}
