import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ProtokeAcoustics
import Vision

/// `protokealign artwork-mask`: subject mask, faces and attention saliency from Apple's Vision framework.
/// Local and OS-provided (no downloaded weights). Writes an 8-bit mask PNG at the image size and a JSON
/// report; the caller (artwork.py) builds cut-outs, inpainted backgrounds and rim-light sectors from it.
enum ArtworkCommand {
    static let usage = "protokealign artwork-mask --image FILE --mask FILE --report FILE"

    static func handle(_ arguments: [String]) throws -> Bool {
        guard arguments.first == "artwork-mask" else { return false }
        var options = [String: String]()
        var index = 1
        while index + 1 < arguments.count {
            options[arguments[index]] = arguments[index + 1]
            index += 2
        }
        guard let image = options["--image"], let mask = options["--mask"], let report = options["--report"] else {
            throw PerformanceError.audio(usage)
        }
        try run(image: URL(fileURLWithPath: image), mask: URL(fileURLWithPath: mask), report: URL(fileURLWithPath: report))
        return true
    }

    static func run(image: URL, mask: URL, report: URL) throws {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PerformanceError.audio("The artwork could not be read.")
        }
        let width = cg.width, height = cg.height
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        var result: [String: Any] = ["width": width, "height": height]
        var instances = 0
        if #available(macOS 14.0, *) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            if let observation = request.results?.first, !observation.allInstances.isEmpty {
                instances = observation.allInstances.count
                let buffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
                try writeMask(buffer, to: mask, width: width, height: height)
                result["method"] = "Vision foreground instance mask"
            }
        }
        result["instances"] = instances
        if instances == 0 { result["method"] = "none" }
        let faces = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        try handler.perform([faces, saliency])
        result["faces"] = (faces.results ?? []).map { face in
            // Vision's origin is bottom-left; report top-left normalised rectangles
            let b = face.boundingBox
            return [b.minX, 1 - b.maxY, b.width, b.height, Double(face.confidence)]
        }
        if let salient = saliency.results?.first?.salientObjects {
            result["salient"] = salient.map { o in
                let b = o.boundingBox
                return [b.minX, 1 - b.maxY, b.width, b.height, Double(o.confidence)]
            }
        }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        try data.write(to: report, options: .atomic)
    }

    static func writeMask(_ buffer: CVPixelBuffer, to url: URL, width: Int, height: Int) throws {
        let image = CIImage(cvPixelBuffer: buffer)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / image.extent.width,
                                                             y: CGFloat(height) / image.extent.height))
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        guard let cg = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: width, height: height),
                                             format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw PerformanceError.audio("The subject mask could not be written.")
        }
        CGImageDestinationAddImage(destination, cg, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PerformanceError.audio("The subject mask could not be written.")
        }
    }
}
