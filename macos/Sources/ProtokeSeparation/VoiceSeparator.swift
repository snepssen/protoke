import Foundation
import ProtokeNumerics
import ProtokeOnnx

public struct Stereo: Sendable, Equatable {
    public var left: [Float], right: [Float]
    public init(left: [Float], right: [Float]) { (self.left, self.right) = (left, right) }
}

/// Splits a mix into the voice and everything else with an MDX-Net model
/// (`UVR-MDX-NET-Inst_HQ_3`), which finds the accompaniment. The voice is what
/// remains, so the two parts add up to the mix.
///
/// The method is that of python-audio-separator (MIT), with one correction:
/// that program multiplies the accompaniment by the mix's peak a second time,
/// which leaves music in the voice of every song that is not mastered to 0 dB.
public final class VoiceSeparator {
    public static let rate = 44_100
    static let bins = 3072, frames = 256
    static let chunk = ShortTimeTransform.hop * (frames - 1), margin = ShortTimeTransform.size / 2
    /// Neighbouring pieces overlap by a quarter.
    static let step = chunk * 3 / 4
    /// The level the model was fitted at, and its accompaniment's own correction.
    static let peak: Float = 0.9, compensation: Float = 1.022

    private let session: OnnxSession
    public var runtimeVersion: String { session.runtime.version }

    public init(model: URL, library: URL) throws {
        session = try OnnxSession(OnnxRuntime(library: library), model: model)
        guard try session.inputShape("input").suffix(3) == [4, Self.bins, Self.frames] else {
            throw OnnxError("\(model.lastPathComponent) is not the separation model this build knows.")
        }
    }

    public func separate(left: [Float], right: [Float], progress: (Double, String) -> Void = { _, _ in }) throws -> (voice: Stereo, accompaniment: Stereo) {
        try Self.separate(left: left, right: right, progress: progress) { spectrum in
            let input = try Tensor(session.runtime, spectrum, shape: [1, 4, Self.bins, Self.frames])
            guard let output = try session.run([("input", input)], outputs: ["output"]).first, output.shape == input.shape else {
                throw OnnxError("The separation model gave an answer of the wrong size.")
            }
            return try output.withElements(Float.self) { Array($0) }
        }
    }

    static func separate(left: [Float], right: [Float], progress: (Double, String) -> Void, model: ([Float]) throws -> [Float]) throws -> (voice: Stereo, accompaniment: Stereo) {
        guard !left.isEmpty, left.count == right.count else { throw OnnxError("There is no audio to separate.") }
        let loudest = max(left.reduce(0) { max($0, abs($1)) }, right.reduce(0) { max($0, abs($1)) })
        guard loudest.isFinite else { throw OnnxError("The audio holds values that are not numbers.") }
        let level = loudest > peak ? peak / loudest : 1

        let count = left.count, room = chunk - 2 * margin, length = 2 * margin + count + room - count % room
        func padded(_ channel: [Float]) -> [Float] {
            var result = [Float](repeating: 0, count: length + chunk)
            for i in 0..<count { result[margin + i] = channel[i] * level }
            return result
        }
        let a = padded(left), b = padded(right), transform = ShortTimeTransform()
        var one = [Double](repeating: 0, count: length), two = one, weight = one
        let starts = Array(stride(from: 0, to: margin + count, by: step))
        for (index, start) in starts.enumerated() {
            progress(0.05 + 0.9 * Double(index) / Double(starts.count), "Separating the voice")
            var spectrum = transform.forward(a[start..<start + chunk], b[start..<start + chunk], bins: bins)
            // The model never hears the lowest three bins.
            for plane in 0..<4 { for i in 0..<3 * frames { spectrum[plane * bins * frames + i] = 0 } }
            let part = try model(spectrum).withUnsafeBufferPointer { transform.inverse($0, bins: bins, frames: frames) }
            let end = min(start + chunk, length), fade = hanning(end - start)
            for i in 0..<end - start {
                one[start + i] += Double(part.left[i]) * fade[i]
                two[start + i] += Double(part.right[i]) * fade[i]
                weight[start + i] += fade[i]
            }
        }
        func rest(_ mix: [Float], _ sum: [Double]) -> (voice: [Float], other: [Float]) {
            var voice = mix, other = mix
            for i in 0..<count {
                other[i] = Float(sum[margin + i] / weight[margin + i]) / level * compensation
                voice[i] = mix[i] - other[i]
            }
            return (voice, other)
        }
        let first = rest(left, one), second = rest(right, two)
        progress(0.96, "Saving the separated voice")
        return (Stereo(left: first.voice, right: second.voice), Stereo(left: first.other, right: second.other))
    }
}

/// A 16-bit stereo WAV file, there only when it is complete.
public enum WaveFile {
    public static func write(_ audio: Stereo, rate: Int, to file: URL) throws {
        let bytes = audio.left.count * 4
        guard bytes < Int(UInt32.max) - 64 else { throw OnnxError("The song is too long for a WAV file.") }
        var data = Data(capacity: 44 + bytes)
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func number<N: FixedWidthInteger>(_ value: N) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + bytes)); text("WAVEfmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(2))
        number(UInt32(rate)); number(UInt32(rate * 4)); number(UInt16(4)); number(UInt16(16)); text("data"); number(UInt32(bytes))
        var samples = [Int16](repeating: 0, count: audio.left.count * 2)
        for i in audio.left.indices {
            samples[2 * i] = Int16(min(max((audio.left[i] * 32_768).rounded(), -32_768), 32_767)).littleEndian
            samples[2 * i + 1] = Int16(min(max((audio.right[i] * 32_768).rounded(), -32_768), 32_767)).littleEndian
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: file, options: .atomic)
    }
}
