import Foundation
import ProtokeAudio
import Testing
@testable import ProtokeSeparation

struct VoiceSeparatorTests {
    private func noise(_ count: Int, _ seed: UInt64, level: Float = 0.3) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * level
        }
    }

    @Test func theTransformComesBackToTheSignal() {
        let left = noise(VoiceSeparator.chunk, 1), right = noise(VoiceSeparator.chunk, 2), transform = ShortTimeTransform(), bins = ShortTimeTransform.size / 2 + 1
        let spectrum = transform.forward(left[...], right[...], bins: bins)
        let back = spectrum.withUnsafeBufferPointer { transform.inverse($0, bins: bins, frames: VoiceSeparator.frames) }
        #expect(back.left.count == left.count)
        #expect(zip(back.left, left).allSatisfy { abs($0 - $1) < 1e-5 } && zip(back.right, right).allSatisfy { abs($0 - $1) < 1e-5 })
    }

    @Test func aToneIsInItsOwnBinAndChannel() {
        // A multiple of six bins starts every frame at the same phase.
        let bin = 204, count = VoiceSeparator.chunk, frames = VoiceSeparator.frames
        let tone = (0..<count).map { Float(cos(2 * .pi * Double(bin * $0) / Double(ShortTimeTransform.size))) }
        let spectrum = ShortTimeTransform().forward(tone[...], [Float](repeating: 0, count: count)[...], bins: VoiceSeparator.bins)
        let middle = frames / 2, plane = VoiceSeparator.bins * frames
        #expect(abs(spectrum[bin * frames + middle] - Float(ShortTimeTransform.size) / 4) < 1)
        #expect(abs(spectrum[(bin + 5) * frames + middle]) < 0.01 && abs(spectrum[2 * plane + bin * frames + middle]) < 0.01)
    }

    /// A model that calls everything accompaniment leaves no voice, however loud or quiet the song is.
    @Test(arguments: [Float(0.05), 0.5, 1]) func theLevelOfTheSongDoesNotLeakMusicIntoTheVoice(level: Float) throws {
        let count = 300_000, left = noise(count, 3, level: level), right = noise(count, 4, level: level)
        let parts = try VoiceSeparator.separate(left: left, right: right, progress: { _, _ in }) { $0.map { $0 / VoiceSeparator.compensation } }
        #expect(parts.voice.left.count == count && parts.accompaniment.right.count == count)
        // Only the three lowest and the highest bins, which the model never hears, remain.
        func power(_ values: [Float]) -> Float { values.reduce(0) { $0 + $1 * $1 } }
        #expect(power(parts.voice.left) < 0.003 * power(left) && power(parts.voice.right) < 0.003 * power(right))
        #expect(zip(left, zip(parts.voice.left, parts.accompaniment.left)).allSatisfy { abs($0 - $1.0 - $1.1) < 1e-5 })
    }

    @Test func aShortSongAndAnEmptyOne() throws {
        let parts = try VoiceSeparator.separate(left: [0.5], right: [-0.5], progress: { _, _ in }) { $0.map { _ in 0 } }
        #expect(parts.voice == Stereo(left: [0.5], right: [-0.5]))
        #expect(throws: (any Error).self) { try VoiceSeparator.separate(left: [], right: [], progress: { _, _ in }) { $0 } }
        #expect(throws: (any Error).self) { try VoiceSeparator.separate(left: [.infinity], right: [0], progress: { _, _ in }) { $0 } }
    }

    @Test func aWaveFileIsReadBackAsItWasWritten() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("separation-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try WaveFile.write(Stereo(left: [0, 0.5, -1, 2], right: [0.25, -0.25, 1, -2]), rate: 44_100, to: file)
        #if canImport(AudioToolbox)
        let back = try AudioDecoder.stereo(file, rate: 44_100)
        #expect(back.left == [0, 0.5, -1, Float(32_767) / 32_768] && back.right == [0.25, -0.25, Float(32_767) / 32_768, -1])
        #endif
    }
}
