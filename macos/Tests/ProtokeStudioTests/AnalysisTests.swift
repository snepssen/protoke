import Foundation
import ProtokeProject
import Testing
@testable import ProtokeDirector
@testable import ProtokeNumerics
@testable import ProtokeStudio

/// The full comparisons with Python are `scripts/music_oracle.py` and `scripts/artwork_oracle.py`.
@Suite struct AnalysisTests {
    private func inFolder(_ work: (String) throws -> Void) throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-analysis-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        try work(ProjectManifest.realPath(place.path))
    }

    /// Eight seconds: a click twice a second over a tone that rises halfway.
    private func song(_ path: String, seconds: Double = 8, level: Double = 1) throws {
        let rate = Double(SoundAnalysis.rate)
        try SongAudio.write((0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate, beat = t.truncatingRemainder(dividingBy: 0.5)
            let click = beat < 0.03 ? sin(2 * .pi * 1800 * t) * exp(-beat * 120) : 0
            return Int16(12_000 * level * (click + 0.4 * sin(2 * .pi * (t < seconds / 2 ? 220 : 330) * t)))
        }, to: path)
    }

    /// The headers of all four kinds, written by hand so that every system tests the same bytes.
    @Test func readsAPicturesSizeFromItsHeader() throws {
        func big(_ n: Int, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(n >> ($0 * 8) & 0xFF) } }
        func little(_ n: Int, _ count: Int) -> [UInt8] { big(n, count).reversed() }
        func text(_ s: String) -> [UInt8] { Array(s.utf8) }
        func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }
        let png = joined([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], big(13, 4), text("IHDR"), big(1920, 4), big(1080, 4), [8, 6, 0, 0, 0])
        // A thumbnail with its own frame header sits inside the first segment.
        let thumbnail = joined([0xFF, 0xD8, 0xFF, 0xC0], big(17, 2), [8], big(9, 2), big(16, 2))
        let jpeg = joined([0xFF, 0xD8, 0xFF, 0xE1], big(2 + thumbnail.count, 2), thumbnail, [0xFF, 0xFF, 0xC4], big(4, 2), [0, 0], [0xFF, 0xC2], big(17, 2), [8], big(720, 2), big(1280, 2), [3])
        func webp(_ kind: String, _ body: [UInt8]) -> [UInt8] { joined(text("RIFF"), little(22, 4), text("WEBP" + kind), little(10, 4), body) }
        let packed: Int = 799 | (599 << 14)
        let lossless = webp("VP8L", joined([0x2F], little(packed, 4), [0, 0, 0, 0, 0]))
        let lossy = webp("VP8 ", joined([0, 0, 0, 0x9D, 0x01, 0x2A], little(640, 2), little(480, 2)))
        let extended = webp("VP8X", joined([0, 0, 0, 0], little(4999, 3), little(3999, 3)))
        func tiff(_ number: (Int, Int) -> [UInt8], _ mark: String) -> [UInt8] {
            let width = joined(number(256, 2), number(3, 2), number(1, 4), number(300, 2), [0, 0]), height = joined(number(257, 2), number(4, 2), number(1, 4), number(200, 4))
            return joined(text(mark), number(42, 2), number(10, 4), [0, 0], number(2, 2), width, height)
        }
        let cases: [(PictureHeader.Kind, Int, Int, [UInt8])] = [
            (.png, 1920, 1080, png), (.jpeg, 1280, 720, jpeg), (.webp, 800, 600, lossless), (.webp, 640, 480, lossy), (.webp, 5000, 4000, extended),
            (.tiff, 300, 200, tiff(big, "MM")), (.tiff, 300, 200, tiff(little, "II")),
        ]
        try inFolder { home in
            let path = home + "/picture"
            for (kind, width, height, bytes) in cases {
                try Data(bytes).write(to: URL(fileURLWithPath: path))
                let found = try #require(PictureHeader(path))
                #expect(found.kind == kind && found.width == width && found.height == height)
                // Cut short anywhere, it is damaged or complete, never a crash or another size.
                for count in 0..<bytes.count {
                    try Data(bytes.prefix(count)).write(to: URL(fileURLWithPath: path))
                    if let part = PictureHeader(path) { #expect(part == found) }
                }
            }
            #expect(PictureHeader(home + "/missing") == nil)
        }
    }

    @Test func numbersMatchNumPy() {
        var random = NumPyRandom(seed: 7)
        #expect(random.choice(10, 10) == [4, 1, 5, 9, 8, 0, 7, 6, 2, 3])
        random = NumPyRandom(seed: 7)
        #expect(random.choice(100, 5) == [60, 67, 90, 57, 88])
        random = NumPyRandom(seed: 3)
        #expect(random.choice(20_000, 60).prefix(6) == [14660, 9488, 11698, 12955, 7809, 9024])
        #expect([10.0, 50, 90].map { percentile([3, 1, 4, 1, 5], $0) } == [1, 3, 4.6])
    }

    @Test func findsTheBeatAndKeepsMeasurements() throws {
        try inFolder { home in
            try song(home + "/song.wav")
            let found = try StemSources(home + "/song.wav", mode: "automatic", ffprobe: nil, vocal: nil)
            #expect(found.tracks.map(\.role) == ["master"] && found.tracks[0].duration == 8_000_000)
            let first = try MusicEvidence(found.tracks, quality: "standard", cache: home + "/cache", ffmpeg: nil)
            let again = try MusicEvidence(found.tracks, quality: "standard", cache: home + "/cache", ffmpeg: nil)
            #expect(!first.sources[0].isReused && again.sources[0].isReused)
            #expect(first.master.measure.values == again.master.measure.values && first.master.measure.events == again.master.measure.events)
            let structure = MusicStructure.build(first, timeline: nil, pcm: nil)
            let bpm = try #require(structure["tempo"]?["bpm"]?.number)
            #expect(abs(bpm - 120) < 2 || abs(bpm - 60) < 1 || abs(bpm - 240) < 4)
        }
    }

    @Test func silenceAndDamagedCachesAreHandled() throws {
        try inFolder { home in
            try song(home + "/quiet.wav", seconds: 2, level: 0)
            let tracks = try StemSources(home + "/quiet.wav", mode: "automatic", ffprobe: nil, vocal: nil).tracks
            let whole = try MusicEvidence(tracks, quality: "standard", cache: home + "/cache", ffmpeg: nil)
            _ = MusicStructure.build(whole, timeline: nil, pcm: nil)
            let kept = try #require(FileManager.default.subpaths(atPath: home + "/cache")?.first { $0.hasSuffix(".f32") })
            var data = try Data(contentsOf: URL(fileURLWithPath: home + "/cache/" + kept))
            data[data.count - 1] ^= 0xFF
            try data.write(to: URL(fileURLWithPath: home + "/cache/" + kept))
            #expect(try !MusicEvidence(tracks, quality: "standard", cache: home + "/cache", ffmpeg: nil).sources[0].isReused)
        }
    }

    @Test func stemsAreFoundByNameAndHaveToFitTheSong() throws {
        try inFolder { home in
            try song(home + "/song.wav")
            try song(home + "/song (Vocals).wav", level: 0.5)
            try song(home + "/song (Drums).wav", seconds: 3)
            let found = try StemSources(home + "/song.wav", mode: "automatic", ffprobe: nil, vocal: nil)
            #expect(found.tracks.map(\.role).sorted() == ["master", "vocals"])
            #expect(!found.warnings.isEmpty)
            #expect(try StemSources(home + "/song.wav", mode: "master", ffprobe: nil, vocal: nil).tracks.count == 1)
            #expect(try StemSources(home + "/song.wav", mode: "automatic", ffprobe: nil, vocal: nil, declared: []).tracks.count == 1)
        }
    }

    @Test func measurementsMadeLaterAreReadAndSavedLikeTheOthers() throws {
        try inFolder { home in
            try song(home + "/song.wav")
            try Data().write(to: URL(fileURLWithPath: home + "/a.bin"))
            let text = """
            {"schema": "protoke.prepared-song/1", "arrays": "a.bin", "files": {"a.bin": {"bytes": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}},
             "song": {"duration": 8.0}, "media": {"master": {"$path": "\(home)/song.wav"}}, "settings": {}, "analysis": {}, "timing": {}, "acoustic": {},
             "music": {"evidence": null, "structure": null}, "direction": {}, "stages": []}
            """
            try Data(text.utf8).write(to: URL(fileURLWithPath: home + "/Song.json"))
            let song = try PreparedState(home + "/Song.json")
            #expect(song.section("music", "evidence") == nil)
            let made = try MusicEvidence(StemSources(song.audio, mode: "automatic", ffprobe: nil, vocal: nil).tracks, quality: "standard", cache: nil, ffmpeg: nil)
            song.keep(made)
            let read = try #require(MusicEvidence(song.section("music", "evidence"), numbers: song.numbers))
            #expect(read.master.measure.values == made.master.measure.values && read.step == made.step && read.duration == made.duration)
            // In the document the song is a file it refers to, not text.
            #expect(song.document["music"]?["evidence"]?["sources"]?.listValue?.first?["path"]?["$path"]?.string == song.audio)
        }
    }

    @Test func aPictureThatCannotBeReadIsRefused() throws {
        try inFolder { home in
            try Data("not a picture".utf8).write(to: URL(fileURLWithPath: home + "/art.png"))
            #expect(throws: (any Error).self) {
                try ArtworkAnalysis.analyse(home + "/art.png", identity: .none, cache: home + "/cache", ffmpeg: "/usr/bin/false", finder: nil)
            }
        }
    }
}
