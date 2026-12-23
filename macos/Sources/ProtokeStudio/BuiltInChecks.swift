import Foundation
import ProtokeDirector
import ProtokeProject

/// Draws and encodes a small made-up scene to see whether rendering works on
/// this computer (`diagnostic_fixture.py`). It uses nothing of the user's.
public struct BuiltInChecks: Sendable {
    public enum Stage: String, CaseIterable, Sendable { case initialise, preview, seek, textureTextVisorAndModulation, encodeAndMux, cancel }
    public enum Result: String, Sendable { case passed, failed, unavailable }

    let renderer: String?, ffmpeg: String?, ffprobe: String?
    private static let width = 320, height = 180

    /// - renderer: the Metal or the portable one. Both take the same scene and answer the same way.
    public init(renderer: String?, ffmpeg: String?, ffprobe: String?) { (self.renderer, self.ffmpeg, self.ffprobe) = (renderer, ffmpeg, ffprobe) }

    public func run() async throws -> [(Stage, Result)] {
        var found: [Stage: Result] = [:]
        if let renderer {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-checks-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            try Self.write(to: folder)
            try await check(renderer, folder, &found)
        }
        return Stage.allCases.map { ($0, found[$0] ?? .unavailable) }
    }

    private func check(_ renderer: String, _ folder: URL, _ found: inout [Stage: Result]) async throws {
        let tool = URL(fileURLWithPath: renderer), scene = folder.appendingPathComponent("composition.json").path
        func answer(_ tool: URL, _ arguments: [String], _ timeout: Double) async throws -> Data? {
            do { return try await HelperProcess(tool, arguments, timeout: timeout, captureOutput: true).run().output } catch {
                try Task.checkCancellation()
                return nil
            }
        }
        guard let probe = try await answer(tool, ["--probe-json"], 16), (try? OrderedJSON.parse(probe))?["ready"]?.flag == true else { return }
        found[.initialise] = .passed

        // Two frames half a second apart: both whole, not the same, and not empty.
        let size = Self.width * Self.height * 4, drawn = try await answer(tool, [scene, "--output", "-"], 25) ?? Data()
        let frames = [18, 54].map { index in index * size + size <= drawn.count ? drawn.dropFirst(index * size).prefix(size) : Data() }
        found[.preview] = frames.allSatisfy { $0.count == size } ? .passed : .failed
        found[.textureTextVisorAndModulation] = frames[0].count == size && !frames[0].elementsEqual(frames[1]) && frames[0].contains { $0 != 0 } ? .passed : .failed

        if let ffmpeg, let ffprobe {
            let video = folder.appendingPathComponent("proof.mp4").path
            let encoding = VideoTool("The check", [ffmpeg, "-v", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(Self.width)x\(Self.height)", "-r", "60", "-i", "pipe:0",
                                                   "-i", folder.appendingPathComponent("Synthetic.wav").path, "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", video],
                                     from: [renderer, scene, "--output", "-"])
            do {
                try await encoding.run()
                let streams = try await answer(URL(fileURLWithPath: ffprobe), ["-v", "error", "-show_entries", "stream=codec_type,nb_frames", "-of", "json", video], 10)
                    .flatMap { try? OrderedJSON.parse($0) }?["streams"]?.items ?? []
                let isWhole = streams.contains { $0["codec_type"]?.text == "video" && $0["nb_frames"]?.text == "120" } && streams.contains { $0["codec_type"]?.text == "audio" }
                found[.encodeAndMux] = isWhole ? .passed : .failed
            } catch is VideoTool.Failure { found[.encodeAndMux] = .failed }
        }
        found[.cancel] = try await stops(tool, scene) ? .passed : .failed
    }

    /// Whether the renderer ends when it is told to. Nobody reads its frames, so it cannot finish first.
    private func stops(_ tool: URL, _ scene: String) async throws -> Bool {
        let process = Process(), frames = Pipe()
        process.executableURL = tool
        process.arguments = [scene, "--output", "-"]
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, frames, FileHandle.nullDevice)
        let (ended, exit) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exit.finish() }
        guard (try? process.run()) != nil else { return false }
        try? await Task.sleep(for: .milliseconds(250))
        let wasRunning = process.isRunning
        // It is ended by force when it does not listen, and that is a failure.
        HelperProcess.stop(process)
        try? frames.fileHandleForReading.close()          // as when an export is stopped: nobody takes its frames any more
        for await _ in ended {}
        process.waitUntilExit()
        try Task.checkCancellation()
        #if os(Windows)
        return wasRunning && process.terminationStatus != 0      // Windows has no gentler way to end a program.
        #else
        return wasRunning && !(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL) && process.terminationStatus != 0
        #endif
    }

    // MARK: The scene

    private static func write(to folder: URL) throws {
        var pixels = [UInt8](), sound = Data()
        for y in 0..<height {
            for x in 0..<width {
                let blue: Int = 65 + (x / 13 * 23 + y / 11 * 7) % 147
                pixels += [UInt8(45 + x % 137), UInt8(45 + y % 105), UInt8(blue), 255] as [UInt8]
            }
        }
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { sound.append(contentsOf: $0) } }
        sound.append(contentsOf: "RIFF".utf8); add(UInt32(96_036)); sound.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(24_000)); add(UInt32(48_000)); add(UInt16(2)); add(UInt16(16))
        sound.append(contentsOf: "data".utf8); add(UInt32(96_000))
        for i in 0..<48_000 { add(Int16((8000 * sin(2 * .pi * 220 * Double(i) / 24_000)).rounded())) }
        for (name, content) in [("Artwork.png", try DirectorImages.png(width, height, pixels)), ("Synthetic.wav", sound), ("composition.json", Data(scene.utf8)),
                                ("Sung.ass", Data((style + words + "\n").utf8)), ("Visor.ass", Data((style + face + "\n").utf8))] {
            try content.write(to: folder.appendingPathComponent(name))
        }
    }

    private static let style = #"""
[Script Info]
ScriptType: v4.00+
PlayResX: 640
PlayResY: 360
ScaledBorderAndShadow: yes
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Lyric,DejaVu Sans,24,&H0000FFFF,&H00AAAAAA,&H00000000,&H55000000,0,0,0,0,100,100,0,0,1,1.4,1,2,18,18,15,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""#
    private static let words = #"""
Dialogue: 0,0:00:00.15,0:00:01.35,Lyric,,0,0,0,,{\an8\pos(320,25)\kf40}Árvíz {\kf40}żółć {\kf40}écho
Dialogue: 0,0:00:00.26,0:00:01.88,Lyric,,0,0,0,,{\an8\pos(320,55)}Zażółć gęślą jaźń · עברית · Ελληνικά
Dialogue: 0,0:00:00.40,0:00:01.95,Lyric,,0,0,0,,{\an2\pos(320,327)}English · á é ő ű · ą ę ł
"""#
    private static let face = #"""
Dialogue: 0,0:00:00.12,0:00:01.85,Lyric,,0,0,0,,{\an7\pos(170,108)\bord5\blur5\1c&HFFC039&\3c&H88A71F&\p1}m 0 42 b 47 -10 84 -3 116 38 l 100 48 b 69 18 42 17 10 54 m 160 42 b 207 -10 244 -3 276 38 l 260 48 b 229 18 202 17 170 54
Dialogue: 1,0:00:00.35,0:00:00.95,Lyric,,0,0,0,,{\an7\pos(212,157)\bord2\1c&HFFC039&\p1}m 0 15 b 68 56 119 56 211 15 b 158 81 53 89 0 15
Dialogue: 1,0:00:00.95,0:00:01.72,Lyric,,0,0,0,,{\an7\pos(212,175)\bord2\1c&HFFD842&\p1}m 0 12 b 68 45 119 45 211 12 b 156 54 53 70 0 12
"""#
    private static let scene = #"""
{"version": 1, "width": 320, "height": 180, "duration": 2000000, "seed": 144, "frameRate": {"numerator": 60, "denominator": 1}, "automationIntensity": 0.8, "signals": [{"id": "drum", "stem": "drums", "stemID": "drums", "feature": "hit", "values": [{"time": 0, "value": 0}, {"time": 600000, "value": 0}, {"time": 800000, "value": 1}, {"time": 960000, "value": 0}]}, {"id": "bass", "stem": "bass", "stemID": "bass", "feature": "smoothed", "values": [{"time": 0, "value": 0}, {"time": 170000, "value": 0}, {"time": 310000, "value": 0.65}, {"time": 1450000, "value": 1}, {"time": 1900000, "value": 0}]}, {"id": "anticipation", "stem": "vocals", "stemID": "vocals", "feature": "entranceLead", "values": [{"time": 0, "value": 0}, {"time": 180000, "value": 0}, {"time": 270000, "value": 1}, {"time": 600000, "value": 0}]}], "layers": [{"kind": "image", "asset": "Artwork.png", "ambient": true, "lightColor": [0.15, 0.55, 0.91], "values": {"contrast": 0.12, "saturation": 0.14, "vignette": 0.2}, "curves": {"hue": [{"time": 0, "value": 0}, {"time": 1300000, "value": 0.62}]}, "routes": [{"signal": "drum", "parameter": "scale", "amount": 0.16, "combine": "add", "automated": true}, {"signal": "bass", "parameter": "distortion", "amount": 1.2, "combine": "add", "automated": false}, {"signal": "anticipation", "parameter": "light", "amount": 0.42, "combine": "add", "automated": false}, {"signal": "drum", "parameter": "rotation", "amount": 0.055, "combine": "add", "automated": false}, {"signal": "bass", "parameter": "saturation", "amount": 0.25, "combine": "multiply", "automated": false}]}, {"kind": "particles", "color": [0.4, 0.8, 1, 0.6], "values": {"fall": 0.6, "emission": 0.31}, "routes": [{"signal": "drum", "parameter": "emission", "amount": 0.4, "combine": "add", "automated": false}]}, {"kind": "visor", "asset": "Visor.ass", "routes": [{"signal": "bass", "parameter": "glow", "amount": 0.7, "combine": "add", "automated": false}]}, {"kind": "text", "asset": "Sung.ass", "routes": [{"signal": "anticipation", "parameter": "glow", "amount": 0.4, "combine": "add", "automated": false}]}], "cues": [{"word": 0, "text": "écho", "offset": 0, "length": 2, "start": 140000, "end": 340000}, {"word": 1, "text": "żółć", "offset": 0, "length": 4, "start": 340000, "end": 600000}, {"word": 2, "text": "écho", "offset": 0, "length": 3, "start": 600000, "end": 830000}]}
"""#
}
