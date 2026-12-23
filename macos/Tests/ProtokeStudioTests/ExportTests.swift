import Foundation
import Testing
import ProtokeDirector
import ProtokeProject
@testable import ProtokeStudio

/// The comparison with Python is `scripts/export_oracle.py` and `scripts/motion_oracle.py`.
@Suite struct ExportTests {
    private func folder() throws -> String {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.path
    }

    @Test func aVideoNeverReplacesAnotherUnlessAsked() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        func staged(_ text: String) throws -> String {
            let path = home + "/.\(text)"
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
            return path
        }
        let target = home + "/Song.mp4"
        #expect(try VideoFile.publish(staged("first"), to: target, policy: "protect") == target)
        #expect(throws: VideoFile.Exists.self) { try VideoFile.publish(staged("second"), to: target, policy: "protect") }
        #expect(try VideoFile.publish(staged("third"), to: target, policy: "keep") == home + "/Song (2).mp4")
        #expect(try VideoFile.publish(staged("fourth"), to: target, policy: "keep") == home + "/Song (3).mp4")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "first")
        #expect(try VideoFile.publish(staged("fifth"), to: target, policy: "replace") == target)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "fifth")
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func aStoppedEncoderIsNotAFinishedOne() async throws {
        let task = Task { try await VideoTool("Test", ["/bin/sleep", "20"], from: nil).run(progress: nil) }
        try await Task.sleep(for: .milliseconds(200))
        let start = Date()
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(Date().timeIntervalSince(start) < 5)
        await #expect(throws: (any Error).self) { try await VideoTool("Test", ["/bin/sh", "-c", "echo broken >&2; exit 3"], from: nil).run(progress: nil) }
    }

    /// Its programs take a moment to end. Their exit status must not be asked for before that.
    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func stoppingAnExportWithItsOwnFrameSourceWaitsForBothPrograms() async throws {
        let slow = ["/bin/sh", "-c", "trap 'sleep 0.3; exit 1' TERM; while :; do sleep 0.05; done"]
        let task = Task { try await VideoTool("Test", slow, from: slow).run(progress: nil) }
        try await Task.sleep(for: .milliseconds(300))
        let start = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func nothingIsPublishedAfterStopping() throws {
        let board = SongQueue.Board("test", ["Song"], ["/song.wav"])
        #expect(try board.commit { 1 } == 1)
        board.cancel()
        #expect(throws: (any Error).self) { try board.commit { Issue.record("published after stopping") } }
    }

    @Test func aCutTrackStartsAtZero() {
        let track = "[Events]\nDialogue: 0,0:00:01.00,0:00:02.00,Lyric,,0,0,0,,before\nDialogue: 0,0:00:04.50,0:00:06.00,Lyric,,0,0,0,,in, side\n"
        let cut = Compatibility.excerpt(track, from: 4, length: 4)
        #expect(cut.contains("0:00:00.50,0:00:02.00,Lyric,,0,0,0,,in, side") && !cut.contains("before"))
    }

    @Test func theProofClipStaysInsideTheSong() {
        #expect(Exporter.proofFrames(at: 0, duration: 60_000_000) == (0, 240))
        #expect(Exporter.proofFrames(at: 10, duration: 60_000_000) == (540, 240))
        #expect(Exporter.proofFrames(at: 60, duration: 60_000_000) == (3360, 240))
        #expect(Exporter.proofFrames(at: 1, duration: 2_000_000) == (0, 120))
    }

    /// Only an encoder that made two frames of the right size here is used.
    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func aGraphicsCardEncoderMustProveItself() async throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        func program(_ name: String, _ script: String) throws -> String {
            let path = home + "/" + name
            try Data(("#!/bin/sh\n" + script).utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            return path
        }
        let ffmpeg = try program("ffmpeg", """
        case "$*" in
        *-encoders*) printf ' V....D libx264 x\\n V....D h264_vaapi x\\n A....D h264_nvenc not video\\n' ;;
        *renderD128*) exit 1 ;;
        esac
        """)
        let good = try program("ffprobe", #"echo '{"streams":[{"codec_name":"h264","width":64,"height":32,"nb_read_frames":"2"}]}'"#)
        let short = try program("ffprobe-short", #"echo '{"streams":[{"codec_name":"h264","width":64,"height":32,"nb_read_frames":"1"}]}'"#)
        let offered = HardwareEncoder.linux("h264", ["/dev/dri/renderD128", "/dev/dri/renderD129"])
        func states(_ ffprobe: String, _ among: [HardwareEncoder]) async throws -> [HardwareEncoder.State] {
            try await HardwareEncoders().tried("h264", ffmpeg: ffmpeg, ffprobe: ffprobe, width: 64, height: 32, fps: 60, among: among).map(\.state)
        }
        #expect(try await states(good, offered) == [.failed, .works, .notListed])
        #expect(try await states(short, offered) == [.failed, .unverified, .notListed])
        #expect(try await states(good, HardwareEncoder.linux("h264", [])) == [.noDevice, .notListed])
    }
}
