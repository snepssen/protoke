import Foundation
import ProtokeProject

/// A graphics card's own video encoder, reached through FFmpeg on Linux and
/// Windows (`render_composition.probe_encoder`). FFmpeg listing an encoder says
/// nothing about this computer, so each one first makes and decodes two frames.
/// On a Mac the Metal renderer encodes by itself.
public struct HardwareEncoder: Sendable, Equatable {
    public let name: String
    /// Options before the input, or nil when the device it needs is missing.
    let setup: [String]?
    let options: [String]
    public let pixelFormat: String

    public enum State: String, Sendable {
        case notListed = "not-listed", noDevice = "no-device", failed = "initialisation-failed", unverified = "file-unverified", timedOut = "timed-out", works = "valid-file"
    }

    static func candidates(_ codec: String, devices: [String]? = nil) -> [HardwareEncoder] {
        #if os(Windows)
        return [.init(name: codec + "_mf", setup: [], options: ["-hw_encoding", "1", "-pix_fmt", "nv12"], pixelFormat: "nv12"), nvenc(codec)]
        #elseif os(Linux)
        return linux(codec, devices ?? ((try? FileManager.default.contentsOfDirectory(atPath: "/dev/dri")) ?? []).filter { $0.hasPrefix("renderD") }.sorted().map { "/dev/dri/" + $0 })
        #else
        return []
        #endif
    }

    static func linux(_ codec: String, _ devices: [String]) -> [HardwareEncoder] {
        let name = codec + "_vaapi"
        return (devices.isEmpty ? [.init(name: name, setup: nil, options: [], pixelFormat: "nv12")]
                : devices.map { .init(name: name, setup: ["-vaapi_device", $0], options: ["-vf", "format=nv12,hwupload"], pixelFormat: "nv12") }) + [nvenc(codec)]
    }

    private static func nvenc(_ codec: String) -> HardwareEncoder { .init(name: codec + "_nvenc", setup: [], options: ["-pix_fmt", "yuv420p"], pixelFormat: "yuv420p") }
}

/// What was found out about this computer's encoders, once for each size.
public actor HardwareEncoders {
    public static let shared = HardwareEncoders()
    public typealias Trial = (encoder: HardwareEncoder, state: HardwareEncoder.State)
    private var trials: [String: [Trial]] = [:]
    /// Encoders that passed their trial and then failed an export of that size.
    private var failed = Set<String>()

    private static func key(_ width: Int, _ height: Int, _ fps: Int) -> String { "\(width)x\(height)@\(fps)" }

    /// The first encoder that works, or nil: FFmpeg then encodes with the processor.
    func choose(ffmpeg: String, ffprobe: String?, width: Int, height: Int, fps: Int) async throws -> HardwareEncoder? {
        try await tried("h264", ffmpeg: ffmpeg, ffprobe: ffprobe, width: width, height: height, fps: fps)
            .first { $0.state == .works && !failed.contains($0.encoder.name + Self.key(width, height, fps)) }?.encoder
    }

    func failed(_ encoder: HardwareEncoder, width: Int, height: Int, fps: Int) { failed.insert(encoder.name + Self.key(width, height, fps)) }

    public func tried(_ codec: String, ffmpeg: String, ffprobe: String?, width: Int, height: Int, fps: Int, among candidates: [HardwareEncoder]? = nil) async throws -> [Trial] {
        let key = "\(ffmpeg) \(codec) " + Self.key(width, height, fps)
        if candidates == nil, let known = trials[key] { return known }
        let offered = candidates ?? HardwareEncoder.candidates(codec)
        guard !offered.isEmpty, let ffprobe else { return [] }
        let listing = try await HelperProcess(URL(fileURLWithPath: ffmpeg), ["-hide_banner", "-encoders"], timeout: 5, captureOutput: true).answer()
        let listed = Set(String(decoding: listing ?? Data(), as: UTF8.self).split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return parts.count >= 2 && parts[0].count == 6 && parts[0].hasPrefix("V") ? String(parts[1]) : nil
        })
        var found: [Trial] = []
        for encoder in offered {
            let state: HardwareEncoder.State = !listed.contains(encoder.name) ? .notListed : encoder.setup == nil ? .noDevice
                : try await attempt(encoder, codec, ffmpeg, ffprobe, width, height, fps)
            found.append((encoder, state))
        }
        if candidates == nil { trials[key] = found }
        return found
    }

    /// Two frames with the input and conversion of an export.
    private func attempt(_ encoder: HardwareEncoder, _ codec: String, _ ffmpeg: String, _ ffprobe: String, _ width: Int, _ height: Int, _ fps: Int) async throws -> HardwareEncoder.State {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-encoder-trial-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = folder.appendingPathComponent("frames.bgra"), video = folder.appendingPathComponent("probe.mp4").path
        do {
            // Without room for the trial the export goes on with the processor.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(count: width * height * 8).write(to: frames)
        } catch { return .failed }
        do {
            _ = try await HelperProcess(URL(fileURLWithPath: ffmpeg), ["-v", "error"] + (encoder.setup ?? []) + ["-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(width)x\(height)", "-r", "\(fps)", "-i", frames.path]
                                        + encoder.options + ["-c:v", encoder.name, "-frames:v", "2", video], timeout: 8).run()
        } catch let failure as HelperProcess.Failure {
            try Task.checkCancellation()
            return failure.kind == .timeout ? .timedOut : .failed
        }
        let answer = try await HelperProcess(URL(fileURLWithPath: ffprobe), ["-v", "error", "-select_streams", "v:0", "-count_frames", "-show_entries", "stream=codec_name,width,height,nb_read_frames",
                                                                              "-of", "json", video], timeout: 4, captureOutput: true).answer()
        let streams = answer.flatMap { try? OrderedJSON.parse($0) }?["streams"]?.items ?? []
        guard streams.count == 1, let stream = streams.first, stream["nb_read_frames"]?.text == "2", stream["codec_name"]?.text == codec,
              stream["width"]?.double == Double(width), stream["height"]?.double == Double(height) else { return .unverified }
        return .works
    }
}

private extension HelperProcess {
    /// What it printed, or nil when it failed.
    func answer() async throws -> Data? {
        do { return try await run().output } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}
