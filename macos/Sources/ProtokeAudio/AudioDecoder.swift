import Foundation
#if canImport(AudioToolbox)
import AudioToolbox
#endif

public struct AudioError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Mono samples at the rate each analysis asks for, read with the system's own
/// audio decoders, or on other platforms WAV files only. What it does not take
/// (Ogg, more than two channels) throws, and the caller uses FFmpeg.
public enum AudioDecoder {
    public struct Info: Sendable {
        public let rate: Int, channels: Int, frames: Int
        /// The samples are stored as they are played: no encoder delay to allow for.
        public let lossless: Bool
    }

    /// Two equal channels are added at -3 dB for floats and averaged for integers.
    static let mixGain = Float(0.5.squareRoot())

    public static func floats(_ url: URL, rate: Int, seconds: Double? = nil) throws -> [Float] {
        let source = try Source(url, seconds: seconds)
        return try convert(source.channels, from: source.info.rate, to: rate, gain: mixGain)
    }

    /// Both channels; a mono file gives the same samples twice.
    public static func stereo(_ url: URL, rate: Int) throws -> (left: [Float], right: [Float]) {
        let source = try Source(url)
        let resampler = source.info.rate == rate ? nil : try resampler(source.info.rate, rate)
        let channels = source.channels.map { resampler?.floats($0) ?? $0 }
        return (channels[0], channels[channels.count - 1])
    }

    public static func integers(_ url: URL, rate: Int, seconds: Double? = nil) throws -> [Int16] {
        let source = try Source(url, seconds: seconds)
        return try convert(source.channels, from: source.info.rate, to: rate, gain: 0.5).map(integer)
    }

    /// The plain average of the channels at the file's own rate, as the acoustic analysis takes it.
    public static func average(_ url: URL) throws -> (samples: [Float], rate: Int) {
        let source = try Source(url), share = Float(source.channels.count)
        let samples = source.channels.count == 1 ? source.channels[0] : zip(source.channels[0], source.channels[1]).map { ($0 + $1) / share }
        return (samples.map { $0.isFinite ? $0 : 0 }, source.info.rate)
    }

    public static func resample(_ samples: [Float], from input: Int, to output: Int) throws -> [Float] {
        input == output ? samples : try resampler(input, output).floats(samples)
    }

    /// Rounds to the nearest 16-bit value, halves upwards.
    static func integer(_ value: Float) -> Int16 {
        let wide = Int32(min(max(Double(value) * 2_147_483_648, -2_147_483_648), 2_147_483_647))
        return Int16(clamping: (Int64(wide) + 32_768) >> 16)
    }

    /// The range a voice lives in, for measuring how loudly someone sings.
    public static func voiceBand(_ url: URL, rate: Int, seconds: Double? = nil, low: Double = 180, high: Double = 3400) throws -> [Float] {
        let source = try Source(url, seconds: seconds)
        let filters = [Biquad(.high, low, rate: source.info.rate), Biquad(.low, high, rate: source.info.rate)]
        let channels = source.channels.map { Biquad.chain(filters, $0, storedBits: source.integerBits) }
        return try convert(channels, from: source.info.rate, to: rate, gain: mixGain)
    }

    public static func info(_ url: URL) throws -> Info { try Source(url, headerOnly: true).info }

    private static func resampler(_ input: Int, _ output: Int) throws -> Resampler {
        guard let resampler = Resampler(from: input, to: output) else {
            throw AudioError("Audio at \(input) Hz cannot be converted to \(output) Hz.")
        }
        return resampler
    }

    static func convert(_ channels: [[Float]], from input: Int, to output: Int, gain: Float) throws -> [Float] {
        let resampler = input == output ? nil : try resampler(input, output)
        let converted = channels.map { resampler?.floats($0) ?? $0 }
        guard converted.count == 2 else { return converted[0] }
        return zip(converted[0], converted[1]).map { ($1 * gain).addingProduct($0, gain) }
    }
}

/// A second-order Butterworth filter. Its precision follows the file's own
/// samples, and integer audio is cut back to integers between filters.
struct Biquad {
    enum Pass { case low, high }
    let b: (Double, Double, Double), a: (Double, Double)

    init(_ pass: Pass, _ frequency: Double, rate: Int) {
        let w = 2 * Double.pi * frequency / Double(rate), alpha = sin(w) / (2 * 0.707), a0 = 1 + alpha
        let side = pass == .low ? (1 - cos(w)) / 2 : (1 + cos(w)) / 2
        let middle = pass == .low ? 1 - cos(w) : -(1 + cos(w))
        b = (side / a0, middle / a0, side / a0)
        a = (2 * cos(w) / a0, -(1 - alpha) / a0)
    }

    static func chain(_ filters: [Biquad], _ signal: [Float], storedBits: Int?) -> [Float] {
        func run<Real: BinaryFloatingPoint>(_ type: Real.Type, scale: Real, whole: Bool) -> [Float] {
            var values = signal.map { Real($0) * scale }
            for filter in filters {
                let b0 = Real(filter.b.0), b1 = Real(filter.b.1), b2 = Real(filter.b.2)
                let a1 = Real(filter.a.0), a2 = Real(filter.a.1)
                var i1: Real = 0, i2: Real = 0, o1: Real = 0, o2: Real = 0
                for index in values.indices {
                    let i0 = values[index]
                    let o0 = (i1 * b1).addingProduct(i2, b2).addingProduct(i0, b0).addingProduct(o2, a2).addingProduct(o1, a1)
                    (i2, i1, o2, o1) = (i1, i0, o1, o0)
                    values[index] = whole ? min(max(o0, -scale), scale - 1).rounded(.towardZero) : o0
                }
            }
            return values.map { Float($0 / scale) }
        }
        switch storedBits {
        case nil: return run(Float.self, scale: 1, whole: false)
        case 16: return run(Float.self, scale: 32_768, whole: true)
        default: return run(Double.self, scale: 2_147_483_648, whole: true)
        }
    }
}

/// One file's channels as floats, and how wide its integers were.
private struct Source {
    let info: AudioDecoder.Info
    var integerBits: Int?
    var channels: [[Float]] = []

    #if canImport(AudioToolbox)
    init(_ url: URL, seconds: Double? = nil, headerOnly: Bool = false) throws {
        var opened: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &opened) == noErr, let file = opened else {
            throw AudioError("macOS cannot read \(url.lastPathComponent).")
        }
        defer { ExtAudioFileDispose(file) }
        func check(_ status: OSStatus) throws {
            if status != noErr { throw AudioError("Reading \(url.lastPathComponent) failed (\(status)).") }
        }
        var stored = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &stored))
        var frames: Int64 = 0
        size = 8
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames))
        let count = Int(stored.mChannelsPerFrame), rate = Int(stored.mSampleRate)
        guard (1...2).contains(count), (8_000...384_000).contains(rate), stored.mSampleRate == Double(rate), frames >= 0 else {
            throw AudioError("\(url.lastPathComponent) has \(count) channels at \(stored.mSampleRate) Hz, which is not read here.")
        }
        let pcm = stored.mFormatID == kAudioFormatLinearPCM
        let packed = stored.mFormatID == kAudioFormatFLAC || stored.mFormatID == kAudioFormatAppleLossless
        info = .init(rate: rate, channels: count, frames: Int(frames), lossless: pcm || packed)
        if headerOnly { return }
        if pcm { integerBits = stored.mFormatFlags & kAudioFormatFlagIsFloat == 0 ? Int(stored.mBitsPerChannel) : nil }
        if packed { integerBits = stored.mFormatFlags == kAppleLosslessFormatFlag_16BitSourceData ? 16 : 24 }
        // Every integer width up to 24 bits is exact in a 32-bit float.
        var client = AudioStreamBasicDescription(
            mSampleRate: stored.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * count), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * count),
            mChannelsPerFrame: UInt32(count), mBitsPerChannel: 32, mReserved: 0)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client))
        let block = 65_536, wanted = seconds.map { max(1, Int(($0 * Double(rate)).rounded())) } ?? .max
        var buffer = [Float](repeating: 0, count: block * count)
        channels = .init(repeating: [], count: count)
        for index in channels.indices { channels[index].reserveCapacity(Int(frames)) }
        while channels[0].count < wanted {
            var taken = UInt32(min(block, wanted - channels[0].count))
            try buffer.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(count), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                try check(ExtAudioFileRead(file, &taken, &list))
            }
            if taken == 0 { break }
            for channel in 0..<count {
                channels[channel].append(contentsOf: stride(from: channel, to: Int(taken) * count, by: count).lazy.map { buffer[$0] })
            }
        }
        guard !channels[0].isEmpty else { throw AudioError("\(url.lastPathComponent) holds no audio.") }
    }
    #else
    init(_ url: URL, seconds: Double? = nil, headerOnly: Bool = false) throws {
        let file = try WaveFile(url)
        info = .init(rate: file.rate, channels: file.count, frames: file.frames, lossless: true)
        if headerOnly { return }
        integerBits = file.integerBits
        channels = file.channels(first: seconds.map { max(1, Int(($0 * Double(file.rate)).rounded())) } ?? .max)
        guard !channels[0].isEmpty else { throw AudioError("\(url.lastPathComponent) holds no audio.") }
    }
    #endif
}
