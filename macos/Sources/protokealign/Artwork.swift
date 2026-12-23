#if canImport(Vision)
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
        func publish() throws {
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            try data.write(to: report, options: .atomic)
        }
        var instances = 0
        if #available(macOS 14.0, *) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            if (try? handler.perform([request])) != nil,
               let observation = request.results?.first, !observation.allInstances.isEmpty,
               let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler),
               (try? writeMask(buffer, to: mask, width: width, height: height)) != nil {
                instances = observation.allInstances.count
                result["method"] = "Vision foreground instance mask"
            }
        }
        result["instances"] = instances
        if instances == 0 { result["method"] = "none" }
        try publish()
        let faces = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        _ = try? handler.perform([faces])
        _ = try? handler.perform([saliency])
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
        try publish()
        // Store geometry only. Text recognition also locates decorative lines
        // that the character detector cannot split reliably.
        let boxes = VNDetectTextRectanglesRequest()
        boxes.reportCharacterBoxes = true
        let lines = VNRecognizeTextRequest()
        lines.recognitionLevel = .accurate
        if (try? handler.perform([boxes, lines])) != nil {
            func polygon(_ rectangle: VNRectangleObservation) -> [[Double]] {
                [rectangle.topLeft, rectangle.topRight, rectangle.bottomRight, rectangle.bottomLeft]
                    .map { [Double($0.x), Double(1 - $0.y)] }
            }
            result["textPolygons"] = (lines.results ?? []).map { polygon($0) }
                + (boxes.results ?? []).flatMap { observation in
                    if let characters = observation.characterBoxes, !characters.isEmpty {
                        return characters.map { polygon($0) }
                    }
                    return [polygon(observation)]
                }
        }
        try publish()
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
#else
import ProtokeAcoustics

/// Finding the subject of a picture needs Apple's Vision. Elsewhere the studio goes by colour contrast.
enum ArtworkCommand {
    static let usage = "protokealign artwork-mask runs on a Mac only."

    static func handle(_ arguments: [String]) throws -> Bool {
        guard arguments.first == "artwork-mask" else { return false }
        throw PerformanceError.model(usage)
    }
}
#endif
