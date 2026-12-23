import AVFoundation
import CoreVideo
import Foundation
import Metal
import ProtokeComposition
import VideoToolbox

public enum VideoCodec: String, Sendable {
    case h264, hevc
    var code: CMVideoCodecType { self == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC }
}

public struct ExportMetrics: Codable {
    public let compositor: CompositorMetrics
    public let loadSeconds: Double
    public let renderSeconds: Double
    public let encoderSubmitSeconds: Double
    public let finalizationSeconds: Double
    public let hardwareEncoder: Bool
}

private final class SampleSink: @unchecked Sendable {
    let path: URL
    let lock = NSLock()
    var writer: AVAssetWriter?
    var input: AVAssetWriterInput?
    var error: Error?
    var cancelled = false

    init(path: URL) { self.path = path }

    func append(status: OSStatus, sample: CMSampleBuffer?) {
        lock.withLock {
            guard error == nil && !cancelled else { return }
            do {
                guard status == noErr, let sample, let format = sample.formatDescription else {
                    throw RenderFailure.encoder("VideoToolbox returned an invalid video frame (\(status)).")
                }
                if writer == nil {
                    let output = try AVAssetWriter(outputURL: path, fileType: .mp4)
                    output.movieTimeScale = 1_000_000
                    let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
                    guard output.canAdd(video) else { throw RenderFailure.encoder("The encoder format cannot be written to MP4.") }
                    output.add(video)
                    guard output.startWriting() else {
                        throw output.error ?? RenderFailure.encoder("Could not start writing MP4.")
                    }
                    output.startSession(atSourceTime: .zero)
                    writer = output
                    input = video
                }
                guard let writer, let input else { throw RenderFailure.encoder("The MP4 writer is unavailable.") }
                let deadline = ProcessInfo.processInfo.systemUptime + 20
                while !input.isReadyForMoreMediaData && writer.status == .writing
                        && ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.002)
                }
                guard input.isReadyForMoreMediaData && input.append(sample) else {
                    throw writer.error ?? RenderFailure.encoder("Writing the compressed frame timed out.")
                }
            } catch {
                self.error = error
            }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            writer?.cancelWriting()
        }
    }

    func check() throws {
        if let failure = lock.withLock({ error }) { throw failure }
    }

    func finish(at end: CMTime) throws {
        try check()
        guard let writer, let input else { throw RenderFailure.encoder("No video frames were encoded.") }
        writer.endSession(atSourceTime: end)
        input.markAsFinished()
        let completed = DispatchSemaphore(value: 0)
        writer.finishWriting { completed.signal() }
        guard completed.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
            writer.cancelWriting()
            throw writer.error ?? RenderFailure.encoder("The MP4 writer did not finish.")
        }
    }
}

private final class HardwareEncoder {
    let session: VTCompressionSession
    let sink: SampleSink
    private var invalidated = false

    init(output: URL, composition: Composition, codec: VideoCodec, bitrate: Int) throws {
        sink = SampleSink(path: output)
        let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var encoder: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
            width: Int32(composition.width), height: Int32(composition.height), codecType: codec.code,
            encoderSpecification: specification, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: { context, _, status, _, sample in
                if let context {
                    Unmanaged<SampleSink>.fromOpaque(context).takeUnretainedValue().append(status: status, sample: sample)
                }
            }, refcon: Unmanaged.passUnretained(sink).toOpaque(), compressionSessionOut: &encoder)
        guard status == noErr, let encoder else {
            throw RenderFailure.unavailable("Hardware \(codec.rawValue.uppercased()) encoding is unavailable at this size (\(status)).")
        }
        session = encoder
        let rate = Double(composition.frameRate.numerator) / Double(composition.frameRate.denominator)
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate)),
            (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: rate)),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 2)),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (key, value) in properties {
            let code = VTSessionSetProperty(session, key: key, value: value)
            guard code == noErr else { throw RenderFailure.encoder("Could not set \(key) (\(code)).") }
        }
        let prepare = VTCompressionSessionPrepareToEncodeFrames(session)
        guard prepare == noErr else { throw RenderFailure.encoder("Could not prepare VideoToolbox (\(prepare)).") }
        var actual: CFTypeRef?
        let query = withUnsafeMutablePointer(to: &actual) { pointer in
            VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                  allocator: kCFAllocatorDefault, valueOut: UnsafeMutableRawPointer(pointer))
        }
        guard query == noErr, (actual as? NSNumber)?.boolValue == true else {
            throw RenderFailure.unavailable("VideoToolbox did not confirm a hardware encoder.")
        }
    }

    deinit { invalidate() }

    private func invalidate() {
        if !invalidated {
            VTCompressionSessionInvalidate(session)
            invalidated = true
        }
    }

    func cancel() {
        sink.cancel()
        invalidate()
    }

    func submit(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime) throws {
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts,
            duration: duration, frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil)
        guard status == noErr else { throw RenderFailure.encoder("VideoToolbox could not encode a frame (\(status)).") }
        try sink.check()
    }

    func finish(at end: CMTime) throws {
        let status = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard status == noErr else { throw RenderFailure.encoder("VideoToolbox could not flush the export (\(status)).") }
        try sink.finish(at: end)
    }
}

public enum VideoExport {
    /// Renders into a bounded pool of IOSurfaces. VideoToolbox receives those same surfaces.
    public static func run(composition: Composition, baseURL: URL, output: URL?,
                           codec: VideoCodec = .h264, bitrate: Int = 12_000_000,
                           cancelled: () -> Bool = { false },
                           rawFrame: Int? = nil,
                           consumeFrame: ((CVPixelBuffer) throws -> Void)? = nil,
                           progress: (Int64) -> Void = { _ in }) throws -> ExportMetrics {
        let start = ProcessInfo.processInfo.systemUptime
        let frames: Range<Int>
        if let rawFrame {
            guard output == nil, consumeFrame != nil, (0..<composition.frameCount).contains(rawFrame) else {
                throw RenderFailure.resource("Choose a frame within the composition for raw output.")
            }
            frames = rawFrame..<(rawFrame + 1)
        } else {
            frames = 0..<composition.frameCount
        }
        let compositor = try MetalCompositor(composition: composition, baseURL: baseURL)
        let encoder = try output.map { try HardwareEncoder(output: $0, composition: composition, codec: codec, bitrate: bitrate) }
        var completed = false
        defer {
            if !completed {
                encoder?.cancel()
                if let output { try? FileManager.default.removeItem(at: output) }
            }
        }
        var textureCache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, compositor.device, nil, &textureCache)
        var pool: CVPixelBufferPool?
        let pixelAttributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: composition.width, kCVPixelBufferHeightKey: composition.height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        let poolStatus = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, pixelAttributes as CFDictionary, &pool)
        guard cacheStatus == kCVReturnSuccess, let textureCache, poolStatus == kCVReturnSuccess, let pool else {
            throw RenderFailure.resource("Metal-compatible video surfaces could not be allocated.")
        }
        let threshold = [kCVPixelBufferPoolAllocationThresholdKey: 8] as CFDictionary
        let begin = ProcessInfo.processInfo.systemUptime
        let rate = composition.frameRate
        let step = CMTime(value: Int64(rate.denominator), timescale: Int32(rate.numerator))
        let end = CMTime(value: composition.duration, timescale: 1_000_000)
        var draw = 0.0, encoded = 0.0
        for frame in frames {
            if cancelled() { throw CancellationError() }
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                var status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, threshold, &buffer)
                let deadline = ProcessInfo.processInfo.systemUptime + 15
                while status == kCVReturnWouldExceedAllocationThreshold && !cancelled()
                        && ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.002)
                    status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, threshold, &buffer)
                }
                if cancelled() { throw CancellationError() }
                guard status == kCVReturnSuccess, let buffer else {
                    throw RenderFailure.resource("The video surface pool did not return a frame (\(status)).")
                }
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                      kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                      kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                      kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                var surface: CVMetalTexture?
                let textureStatus = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer,
                    nil, .bgra8Unorm, composition.width, composition.height, 0, &surface)
                guard textureStatus == kCVReturnSuccess, let surface, let texture = CVMetalTextureGetTexture(surface) else {
                    throw RenderFailure.resource("Could not bind the video surface to Metal.")
                }
                let renderStart = ProcessInfo.processInfo.systemUptime
                try compositor.render(time: rate.time(for: frame), into: texture)
                draw += ProcessInfo.processInfo.systemUptime - renderStart
                if let consumeFrame {
                    try withExtendedLifetime(surface) { try consumeFrame(buffer) }
                }
                if let encoder {
                    let enqueue = ProcessInfo.processInfo.systemUptime
                    try withExtendedLifetime(surface) {
                        let pts = CMTime(value: Int64(frame) * step.value, timescale: step.timescale)
                        try encoder.submit(buffer, pts: pts, duration: CMTimeMinimum(step, end - pts))
                    }
                    encoded += ProcessInfo.processInfo.systemUptime - enqueue
                }
            }
            if frame.isMultiple(of: 15) { progress(rate.time(for: frame)) }
        }
        if cancelled() { throw CancellationError() }
        let finish = ProcessInfo.processInfo.systemUptime
        if let encoder { try encoder.finish(at: end) }
        completed = true
        progress(composition.duration)
        return ExportMetrics(compositor: compositor.metrics, loadSeconds: begin - start, renderSeconds: draw,
                             encoderSubmitSeconds: encoded, finalizationSeconds: ProcessInfo.processInfo.systemUptime - finish,
                             hardwareEncoder: encoder != nil)
    }
}
