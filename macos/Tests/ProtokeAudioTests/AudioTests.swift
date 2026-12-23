import Foundation
import Testing
@testable import ProtokeAudio

/// A 16-bit WAV file with one array per channel.
private func wav(_ channels: [[Int16]], rate: Int) throws -> URL {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let size = channels[0].count * channels.count * 2
    data.append(Data("RIFF".utf8)); put(UInt32(36 + size)); data.append(Data("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(channels.count)); put(UInt32(rate)); put(UInt32(rate * channels.count * 2))
    put(UInt16(channels.count * 2)); put(UInt16(16)); data.append(Data("data".utf8)); put(UInt32(size))
    for frame in channels[0].indices { for channel in channels { put(channel[frame]) } }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
    try data.write(to: url)
    return url
}

private func tone(_ frequency: Double, rate: Int, count: Int) -> [Float] {
    (0..<count).map { Float(0.5 * sin(2 * .pi * frequency * Double($0) / Double(rate))) }
}

@Test func resamplingKeepsTheClock() throws {
    // Sample n of the result is the signal at n/output seconds: no delay.
    for (input, output) in [(44_100, 24_000), (48_000, 16_000), (44_100, 16_000), (22_050, 24_000)] {
        let result = try #require(Resampler(from: input, to: output)).floats(tone(440, rate: input, count: input))
        #expect(result.count == output)
        let expected = tone(440, rate: output, count: output)
        #expect(zip(result, expected).dropFirst(200).dropLast(200).allSatisfy { abs($0 - $1) < 1e-3 })
    }
}

@Test func resamplingRemovesWhatTheNewRateCannotHold() throws {
    let result = try #require(Resampler(from: 48_000, to: 16_000)).floats(tone(12_000, rate: 48_000, count: 48_000))
    #expect(result.dropFirst(200).dropLast(200).allSatisfy { abs($0) < 1e-3 })
}

@Test func veryShortAudioIsConverted() throws {
    let resampler = try #require(Resampler(from: 48_000, to: 16_000))
    #expect(resampler.floats([]).isEmpty)
    #expect(resampler.floats([1]).count == 1)
    #expect(resampler.floats([1, 1, 1, 1]).count == 2)
}

@Test func channelsMixAtTheQualifiedLevels() throws {
    let url = try wav([[16_384, -16_384, 100], [16_384, 0, 101]], rate: 16_000)
    defer { try? FileManager.default.removeItem(at: url) }
    let floats = try AudioDecoder.floats(url, rate: 16_000)
    #expect(abs(floats[0] - 0.70710678) < 1e-6 && abs(floats[1] + 0.35355339) < 1e-6)
    #expect(try AudioDecoder.integers(url, rate: 16_000) == [16_384, -8_192, 101])
    #expect(try AudioDecoder.floats(url, rate: 16_000, seconds: 2 / 16_000).count == 2)
    let info = try AudioDecoder.info(url)
    #expect(info.rate == 16_000 && info.channels == 2 && info.frames == 3 && info.lossless)
}

@Test func theVoiceBandDropsRumbleAndKeepsSinging() throws {
    func level(_ frequency: Double) throws -> Float {
        let url = try wav([tone(frequency, rate: 44_100, count: 44_100).map { Int16($0 * 32_767) }], rate: 44_100)
        defer { try? FileManager.default.removeItem(at: url) }
        return try AudioDecoder.voiceBand(url, rate: 4_000).dropFirst(500).dropLast(100).map(abs).max() ?? 0
    }
    #expect(try level(30) < 0.03)
    #expect(try level(700) > 0.45)
}

@Test func unreadableAudioIsRefused() throws {
    let surround = try wav(Array(repeating: [1, 2, 3], count: 6), rate: 48_000)
    defer { try? FileManager.default.removeItem(at: surround) }
    #expect(throws: AudioError.self) { try AudioDecoder.floats(surround, rate: 16_000) }
    #expect(throws: AudioError.self) { try AudioDecoder.info(URL(fileURLWithPath: "/nonexistent.wav")) }
}

/// The reader Linux and Windows use gives the samples the system's decoder gives.
@Test func ownWavReaderAgreesWithTheSystem() throws {
    func file(code: Int, bits: Int, extensible: Bool, _ samples: Data, channels: Int = 2) throws -> URL {
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let format = extensible ? 40 : 16
        data.append(Data("RIFF".utf8)); put(UInt32(4 + 8 + format + 8 + 3 + 1 + 8 + samples.count)); data.append(Data("WAVEfmt ".utf8))
        put(UInt32(format)); put(UInt16(extensible ? 0xFFFE : code)); put(UInt16(channels)); put(UInt32(44_100)); put(UInt32(44_100 * channels * bits / 8))
        put(UInt16(channels * bits / 8)); put(UInt16(bits))
        if extensible {
            put(UInt16(22)); put(UInt16(bits)); put(UInt32(channels == 2 ? 3 : 4)); put(UInt16(code))
            data.append(contentsOf: [0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71])
        }
        // A chunk of odd length is padded.
        data.append(Data("note".utf8)); put(UInt32(3)); data.append(contentsOf: [1, 2, 3, 0])
        data.append(Data("data".utf8)); put(UInt32(samples.count)); data.append(samples)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        try data.write(to: url)
        return url
    }
    let noise = Data((0..<4_800).map { UInt8(truncatingIfNeeded: $0 &* 197 &+ $0 >> 3) })
    var reals = Data(), doubles = Data()
    for index in 0..<600 {
        let value = 0.9 * sin(Double(index) * 0.37)
        withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { reals.append(contentsOf: $0) }
        withUnsafeBytes(of: value.bitPattern.littleEndian) { doubles.append(contentsOf: $0) }
    }
    for (code, bits, samples) in [(1, 8, noise), (1, 16, noise), (1, 24, noise), (1, 32, noise), (3, 32, reals), (3, 64, doubles)] {
        for extensible in [false, true] {
            let url = try file(code: code, bits: bits, extensible: extensible, samples)
            defer { try? FileManager.default.removeItem(at: url) }
            let own = try WaveFile(url), channels = own.channels()
            #expect(own.frames == samples.count / (bits / 4) && own.integerBits == (code == 1 ? bits : nil))
            let (left, right) = try AudioDecoder.stereo(url, rate: 44_100)
            #expect(channels[0] == left && channels[1] == right, "\(bits) bits, format \(code)")
            #expect(try AudioDecoder.info(url).frames == own.frames)
        }
    }
}
