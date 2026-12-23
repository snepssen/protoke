import Foundation
import ProtokeAudio
import ProtokeProject

/// Sound for listening and measuring, in one channel.
enum SongAudio {
    /// 16-bit samples at 16 kHz.
    static func samples(_ path: String, ffmpeg: String?) throws -> [Int16] {
        if let own = try? AudioDecoder.integers(URL(fileURLWithPath: path), rate: SoundAnalysis.rate) { return own }
        let data = try decoded(path, ["-ar", String(SoundAnalysis.rate), "-f", "s16le", "-c:a", "pcm_s16le"], ffmpeg)
        guard data.count >= 2 else { throw PreparedState.Unsupported("It holds no audio.") }
        return data.withUnsafeBytes { raw in (0..<raw.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
    }

    static func floats(_ path: String, rate: Int, ffmpeg: String?) throws -> [Float] {
        if let own = try? AudioDecoder.floats(URL(fileURLWithPath: path), rate: rate) { return own }
        let data = try decoded(path, ["-ar", String(rate), "-f", "f32le"], ffmpeg)
        guard data.count >= 4 else { throw PreparedState.Unsupported("It holds no audio.") }
        return data.withUnsafeBytes { raw in (0..<raw.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
    }

    /// The file itself when Protoke's tools can read it, or else a stereo copy in `folder`.
    static func readable(_ path: String, ffmpeg: String?, folder: String) throws -> String {
        if (try? AudioDecoder.info(URL(fileURLWithPath: path))) != nil { return path }
        guard let ffmpeg else { throw PreparedState.Unsupported("This audio needs FFmpeg, which was not found.") }
        let copy = folder + "/stereo.wav"
        try HelperProcess(URL(fileURLWithPath: ffmpeg), ["-v", "error", "-y", "-i", path, "-map", "0:a:0", "-ac", "2", "-ar", "44100", "-c:a", "pcm_f32le", copy], timeout: 900).runAndWait()
        return copy
    }

    /// More than two channels, or a format only FFmpeg reads.
    private static func decoded(_ path: String, _ format: [String], _ ffmpeg: String?) throws -> Data {
        guard let ffmpeg else { throw PreparedState.Unsupported("This audio needs FFmpeg, which was not found.") }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-\(UUID().uuidString).pcm")
        defer { try? FileManager.default.removeItem(at: target) }
        try HelperProcess(URL(fileURLWithPath: ffmpeg), ["-v", "error", "-i", path, "-map", "0:a:0", "-ac", "1"] + format + [target.path], timeout: 900).runAndWait()
        return try Data(contentsOf: target)
    }

    static func write(_ samples: [Int16], to path: String) throws {
        var data = Data(capacity: 44 + samples.count * 2)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let rate = UInt32(SoundAnalysis.rate), size = UInt32(samples.count * 2)
        data.append(contentsOf: "RIFF".utf8); add(size + 36); data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(rate); add(rate * 2); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: "data".utf8); add(size)
        samples.withUnsafeBufferPointer { values in
            #if _endian(little)
            data.append(Data(buffer: values))
            #else
            values.forEach { add($0) }
            #endif
        }
        try data.write(to: URL(fileURLWithPath: path))
    }
}
