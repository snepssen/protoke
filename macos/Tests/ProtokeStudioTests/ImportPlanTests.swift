import Foundation
@testable import ProtokeStudio
import Testing

struct ImportPlanTests {
    private let folder: String
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    /// Two seconds of clicks that no other `seed` shares, starting `delay` samples late.
    @discardableResult private func file(_ name: String, seed: Int = 1, gain: Double = 0.3, delay: Int = 0, seconds: Int = 12) throws -> String {
        let path = folder + "/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15, samples = [Int16](repeating: 0, count: seconds * 16_000)
        func next() -> Double { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Double(state % 10_000) / 10_000 }
        var at = 0
        while at < samples.count {
            let level = gain * (0.4 + 0.6 * next())
            for i in 0..<1200 where samples.indices.contains(at + i + delay) { samples[at + i + delay] = Int16(32_000 * level * exp(-Double(i) / 300) * (next() * 2 - 1)) }
            at += 2_000 + Int(next() * 6_000)
        }
        try SongAudio.write(samples, to: path)
        return path
    }
    private func plan(_ paths: [String], _ mode: ImportPlan.Mode, _ source: ImportPlan.Source) throws -> ImportPlan { try ImportPlan(paths, mode: mode, source: source, ffprobe: nil) }
    private func roles(_ plan: ImportPlan, _ song: String) -> [String] { plan.files(of: song).map(\.role).sorted() }

    @Test func namesSayWhichPartAFileIs() {
        for (name, song, role) in [("Maybe One More (Backing Vocals).wav", "Maybe One More", "backing-vocals"), ("07 Little oddball (FX).wav", "07 Little oddball", "effects"),
                                   ("Song_(Vocals).wav", "Song", "vocals"), ("Song - Lead Guitar 2.wav", "Song", "guitar"), ("drums.wav", "", "drums"), ("01 Bass.wav", "", "bass"),
                                   ("Song Master.wav", "Song", "master"), ("Song [Instrumental].flac", "Song", "accompaniment")] {
            let read = ImportPlan.read("/x/" + name)
            #expect(read.song == song && read.role == role, "\(name): \(read)")
        }
        #expect(ImportPlan.read("/x/Maybe One More.wav").role == nil)
        #expect(ImportPlan.read("/x/Embassy.wav").role == nil)
    }

    @Test func oneSongsStemsBelongTogether() throws {
        let master = try file("Song.wav", seconds: 2)
        let stems = try ["Vocals", "Drums", "Bass"].map { try file("Song Stems/Song (\($0)).wav", seconds: 2) }
        let plan = try plan(stems, .single, .stems)
        #expect(plan.songs == ["Song"] && plan.question == nil && plan.canImport)
        // The master beside the folder is found, and says so.
        #expect(plan.files.first { $0.role == "master" }?.path == master && plan.files.first { $0.role == "master" }?.isFound == true)
        #expect(roles(plan, "Song") == ["bass", "drums", "master", "vocals"])
    }

    @Test func stemsNeverBecomeSongsUnasked() throws {
        let stems = try ["Vocals", "Drums"].map { try file("Song (\($0)).wav", seconds: 2) }
        for mode in ImportPlan.Mode.allCases {
            var plan = try plan(stems, mode, .master)
            #expect(plan.question == .stems && !plan.canImport)
            plan.answer(together: true, ffprobe: nil)
            #expect(plan.source == .stems && plan.songs == ["Song"] && plan.canImport)
        }
        // Said to be songs, they are.
        var apart = try plan(stems, .batch, .master)
        apart.answer(together: false, ffprobe: nil)
        #expect(apart.songs.count == 2 && apart.canImport)
        // Two songs for one song are asked about as well.
        let two = try plan([file("One.wav", seconds: 2), file("Two.wav", seconds: 2)], .single, .master)
        #expect(two.question == .severalSongs)
    }

    @Test func batchKeepsSongsApart() throws {
        for song in ["One", "Two"] { for part in ["Vocals", "Bass"] { try file("\(song) Stems/\(song) (\(part)).wav", seconds: 2) } }
        let plan = try plan([folder], .batch, .stems)
        #expect(plan.songs == ["One", "Two"] && plan.canImport)
        #expect(roles(plan, "Two") == ["bass", "vocals"])
        // Files that only name their part belong to their folder.
        for song in ["Three", "Four"] { for part in ["vocals", "drums"] { try file("b/\(song)/\(part).wav", seconds: 2) } }
        #expect(try self.plan([folder + "/b"], .batch, .stems).songs.sorted() == ["Four", "Three"])
        // The same files for one song are not mixed together.
        #expect(try self.plan([folder + "/One Stems/One (Bass).wav", folder + "/Two Stems/Two (Bass).wav"], .single, .stems).question == .severalSongs)
    }

    @Test func unclearFilesAreAskedAbout() throws {
        var plan = try plan([file("Song (Vocals).wav", seconds: 2), file("Song (Vocal).wav", seed: 2, seconds: 2), file("Song (Take 4).wav", seed: 3, seconds: 2)], .single, .stems)
        #expect(!plan.canImport)
        let take = plan.files.first { $0.name.contains("Take") }!
        #expect(take.role.isEmpty)
        plan.move(take.path, to: "Song")
        plan.assign(take.path, role: "none")
        plan.assign(folder + "/Song (Vocal).wav", role: "backing-vocals")
        if plan.question == .severalSongs { plan.answer(together: true, ffprobe: nil) }
        #expect(plan.canImport, "\(plan.problems)")
    }

    @Test func stemsAreLinedUpWithTheMaster() throws {
        let master = try file("Song.wav", seed: 5)
        for delay in [0, 1234] {
            let stem = try file("late \(delay)/Song (Drums).wav", seed: 5, gain: 0.25, delay: delay)
            var plan = try plan([master, stem], .single, .stems)
            plan.assign(master, role: "master")
            let song = try plan.build(ffmpeg: nil, fallback: folder + "/mixes")[0]
            #expect(song.audio == master && song.stems[0].isAligned)
            // The stem starts late, so it is moved forward by as much.
            #expect(abs(Double(song.stems[0].offset) + Double(delay) / 16_000 * 1e6) < 500, "\(song.stems[0].offset)")
        }
        // Another song's stem is not trusted.
        let other = try plan([master, file("Song (Bass).wav", seed: 9)], .single, .stems).build(ffmpeg: nil, fallback: folder + "/mixes")[0]
        #expect(!other.stems[0].isAligned && other.notes.contains { $0.contains("do not sound like") })
    }

    @Test func aMissingMasterIsMixedOnce() throws {
        let stems = [try file("Song (Vocals).wav", seed: 1), try file("Song (Drums).wav", seed: 2)]
        let plan = try plan(stems, .single, .stems)
        #expect(plan.notes("Song").contains { $0.contains("Protoke mixes") })
        let first = try plan.build(ffmpeg: nil, fallback: folder + "/mixes")[0], second = try plan.build(ffmpeg: nil, fallback: folder + "/mixes")[0]
        #expect(first.audio == folder + "/Song.wav" && second.audio == first.audio)
        // A different file of that name stays as it is.
        let kept = Data("mine".utf8)
        try kept.write(to: URL(fileURLWithPath: folder + "/Song.wav"))
        let third = try plan.build(ffmpeg: nil, fallback: folder + "/mixes")[0]
        #expect(third.audio == folder + "/Song 2.wav" && FileManager.default.contents(atPath: folder + "/Song.wav") == kept)
    }
}
