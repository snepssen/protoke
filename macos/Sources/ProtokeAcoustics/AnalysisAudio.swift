#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import ProtokeAudio
import ProtokePhonetics
import ProtokeProject

struct AnalysisAudio {
    let source: URL
    let sampleCount: Int64
    let samples: [Float]
    let origin: Int64

    static func prepare(_ input: AcousticInput, rate: Int) throws -> Self {
        let duration = try length(input.audio)
        guard duration.isFinite, duration > 0, duration <= 1800,
              input.stemOffsetSeconds.isFinite, abs(input.stemOffsetSeconds) <= duration else {
            throw PhoneticError.invalid("Use audio up to 30 minutes and a stem offset within the song duration.")
        }
        let source = input.vocalStem ?? input.audio
        let samples = try decode(source, rate: rate)
        let count = input.vocalStem == nil ? Int64(samples.count) : Int64((duration * Double(rate)).rounded())
        let origin = input.vocalStem == nil ? 0 : Int64((input.stemOffsetSeconds * Double(rate)).rounded())
        guard count > 0, origin + Int64(samples.count) > 0, origin < count else {
            throw PhoneticError.invalid("The analysis audio does not overlap the mix timeline.")
        }
        return Self(source: source, sampleCount: count, samples: samples, origin: origin)
    }

    #if canImport(AVFoundation)
    static func sampleRate(_ url: URL) throws -> Int { Int(try AVAudioFile(forReading: url).fileFormat.sampleRate.rounded()) }

    private static func length(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    static func decode(_ source: URL, rate: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let input = file.processingFormat
        guard file.length > 0, Double(file.length) / input.sampleRate <= 1800,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate,
                                       channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                          channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: output),
              let readBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 8192),
              let monoBuffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8192),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 8192) else {
            throw PhoneticError.invalid("Could not prepare the audio format for acoustic analysis.")
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let reader = MonoReader(file: file, source: readBuffer, mono: monoBuffer)
        var samples = [Float]()
        let maxSamples = 1800 * rate
        while true {
            try Task.checkCancellation()
            var error: NSError?
            let status = converter.convert(to: outputBuffer, error: &error) { requested, state in
                reader.read(requested, state: state)
            }
            if let error = reader.failure ?? error { throw error }
            if let channel = outputBuffer.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength)))
            }
            guard samples.count <= maxSamples + rate else {
                throw PhoneticError.invalid("Analysis audio exceeded the 30-minute limit.")
            }
            if status == .endOfStream { return samples }
            if status == .error {
                throw PhoneticError.invalid("Audio conversion failed.")
            }
        }
    }
    #else
    static func sampleRate(_ url: URL) throws -> Int { try PortableAudio.shared.open(url).rate }

    private static func length(_ url: URL) throws -> Double {
        let audio = try PortableAudio.shared.open(url)
        return Double(audio.samples.count) / Double(audio.rate)
    }

    static func decode(_ source: URL, rate: Int) throws -> [Float] {
        let audio = try PortableAudio.shared.open(source)
        try Task.checkCancellation()
        return try AudioDecoder.resample(audio.samples, from: audio.rate, to: rate)
    }
    #endif

    /// The caller can pad inference windows without changing the song origin.
    func window(start: Int64, count: Int, normalize: Bool) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        let lo = max(0, origin, start)
        let hi = min(sampleCount, origin + Int64(samples.count), start + Int64(count))
        guard lo < hi else { return result }
        let sourceRange = Int(lo - origin)..<Int(hi - origin)
        let targetRange = Int(lo - start)..<Int(hi - start)
        if normalize {
            let slice = samples[sourceRange]
            let mean = slice.reduce(Float(0), +) / Float(slice.count)
            let variance = slice.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(slice.count)
            let scale = 1 / sqrt(variance + 0.0000001)
            for (target, index) in zip(targetRange, sourceRange) { result[target] = (samples[index] - mean) * scale }
        } else {
            result.replaceSubrange(targetRange, with: samples[sourceRange])
        }
        return result
    }
}

#if canImport(AVFoundation)
// AVAudioConverter invokes this input block synchronously on the conversion call.
private final class MonoReader: @unchecked Sendable {
    let file: AVAudioFile
    let source: AVAudioPCMBuffer
    let mono: AVAudioPCMBuffer
    let length: AVAudioFramePosition
    private(set) var failure: Error?

    init(file: AVAudioFile, source: AVAudioPCMBuffer, mono: AVAudioPCMBuffer) {
        self.file = file
        self.source = source
        self.mono = mono
        length = file.length
    }

    func read(_ requested: AVAudioPacketCount,
              state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        do {
            let remaining = length - file.framePosition
            guard remaining > 0 else {
                state.pointee = .endOfStream
                return nil
            }
            try file.read(into: source, frameCount: AVAudioFrameCount(min(Int64(source.frameCapacity), Int64(requested), remaining)))
            if source.frameLength > 0, let channels = source.floatChannelData, let output = mono.floatChannelData?[0] {
                let count = Int(source.frameLength)
                let channelCount = Int(source.format.channelCount)
                for frame in 0..<count {
                    var value: Float = 0
                    for channel in 0..<channelCount { value += channels[channel][frame] }
                    output[frame] = value.isFinite ? value / Float(channelCount) : 0
                }
                mono.frameLength = source.frameLength
                state.pointee = .haveData
                return mono
            }
        } catch { failure = error }
        state.pointee = .endOfStream
        return nil
    }
}
#else
/// Files as one channel at their own rate. WAV files are read directly and
/// FFmpeg reads the rest. One command asks for the same file several times.
private final class PortableAudio: @unchecked Sendable {
    static let shared = PortableAudio()
    private let lock = NSLock()
    private var opened: [String: (samples: [Float], rate: Int)] = [:]

    func open(_ url: URL) throws -> (samples: [Float], rate: Int) {
        lock.lock()
        defer { lock.unlock() }
        if let known = opened[url.path] { return known }
        let audio = try (try? AudioDecoder.average(url)) ?? convert(url)
        guard !audio.samples.isEmpty, Double(audio.samples.count) / Double(audio.rate) <= 1800 else {
            throw PhoneticError.invalid("Use audio up to 30 minutes long.")
        }
        opened[url.path] = audio
        return audio
    }

    private func convert(_ url: URL) throws -> (samples: [Float], rate: Int) {
        let environment = ProcessInfo.processInfo.environment
        let named = environment["LYRIC_VIDEO_FFMPEG"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        guard let ffmpeg = named ?? AcousticQualification.locate("ffmpeg", environment: environment) else {
            throw PhoneticError.invalid("This audio needs FFmpeg, which was not found.")
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: copy) }
        try HelperProcess(ffmpeg, ["-v", "error", "-nostdin", "-i", url.path, "-map", "0:a:0", "-ac", "2", "-c:a", "pcm_f32le", copy.path], timeout: 900).runAndWait()
        return try AudioDecoder.average(copy)
    }
}
#endif
