import Metal
import VideoToolbox

public enum SystemProbe {
    public static var metalAvailable: Bool { metalDevice != nil }
    public static var metalDevice: String? { MTLCreateSystemDefaultDevice()?.name }

    public static var hardwareH264: Bool {
        let options = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var encoder: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
            width: 1920, height: 1080, codecType: kCMVideoCodecType_H264,
            encoderSpecification: options, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &encoder)
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        return status == noErr && encoder != nil
    }
}
