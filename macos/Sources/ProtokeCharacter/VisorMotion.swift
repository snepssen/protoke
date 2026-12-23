import Foundation
import ProtokeNumerics
import ProtokeProject

public struct CharacterError: LocalizedError, Sendable {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// `face_visor.compile_motion`: a performance's clocked poses compiled to
/// interned two-bit LED masks and per-frame controls.
///
/// `answer` reads `{"rest", "columns", "sampleRate", "performance"}` (or, for the
/// mask compiler alone, `"poses"`): `native_character.py` documents and builds
/// the request. A pose is 19 doubles: 1 when the mouth is the resting mouth
/// itself, its 6 dials, both eyes' openness, gaze x and y, three angles in
/// degrees, position x and y, and lip, lid and hue lighting. The answer is
/// byte-identical to `json.dump` of the Python result.
public enum VisorMotion {
    static let fields = 19

    private struct Request: Decodable {
        let rest: RestingFace, columns: Int, sampleRate: Int
        let performance: Performance?, poses: Packed?
    }

    public static func answer(_ data: Data) throws -> Data {
        let request = try JSONDecoder().decode(Request.self, from: data)
        let rest = try request.rest.face()
        guard let poses = try request.performance?.poses(rest) ?? request.poses?.values else { throw CharacterError("The request has no poses.") }
        guard (1...1000).contains(request.columns), poses.count % fields == 0 else { throw CharacterError("The poses are incomplete.") }
        guard (poses + request.rest.eye + request.rest.mouth + [rest.sharpness]).allSatisfy(\.isFinite) else {
            throw CharacterError("The poses are not finite.")
        }
        return try compile(rest, columns: request.columns, sampleRate: request.sampleRate, fps: Performance.fps, poses: poses)
    }

    private struct FlatRequest: Decodable { let rest: RestingFace, flat: FlatFace, performance: Performance? }

    /// `{"rest", "flat", "performance"}` to the flat face's segments and drawings.
    public static func flat(_ data: Data) throws -> Data {
        let request = try JSONDecoder().decode(FlatRequest.self, from: data)
        let rest = try request.rest.face()
        return try request.flat.answer(rest, poses: request.performance?.poses(rest))
    }

    static func compile(_ rest: Face, columns: Int, sampleRate: Int, fps: Int, poses: [Double]) throws -> Data {
        let bounds = FaceGeometry.matrixBounds(rest)
        let width = bounds.right - bounds.left
        let rows = max(1, Int(((bounds.bottom - bounds.top) * Double(columns) / width).rounded(.toNearestOrEven)))
        let stride = (rows * columns + 3) / 4

        func mask(_ shapes: [[Point]], group: UInt8) throws -> [UInt8] {
            var mask = [UInt8](repeating: 0, count: stride)
            var overflow = false
            FaceGeometry.litCells(shapes, columns: columns, bounds: bounds) { column, row in
                let i = row * columns + column
                if i / 4 < stride { mask[i / 4] |= group << UInt8(2 * (i % 4)) } else { overflow = true }
            }
            if overflow { throw CharacterError("The panel's rows disagree.") }
            return mask
        }

        var mouths: [[Double]: [UInt8]] = [:], eyes: [[Double]: [UInt8]] = [:]
        var identities: [[UInt8]: Int] = [:], patterns = Data()
        var frames = [UInt8]()
        let count = poses.count / fields
        frames.reserveCapacity(count * 110)
        func write(_ text: String) { frames.append(contentsOf: text.utf8) }
        for n in 0..<count {
            let pose = poses[(n * fields)..<((n + 1) * fields)], at = pose.startIndex
            // The exact preset is used for idle cells; moving dials are quantised.
            let dials = pose[at] != 0 ? [rest.mouth.width, rest.mouth.aperture, rest.mouth.curve, rest.mouth.skew, rest.mouth.jag, rest.mouth.weight]
                : pose[(at + 1)..<(at + 7)].map { rounded($0, 3) }
            let look = pose[(at + 7)..<(at + 9)].map { rounded($0, 3) } + pose[(at + 9)..<(at + 11)].map { rounded($0, 1) }
            let lips: [UInt8], lids: [UInt8]
            if let known = mouths[dials] { lips = known } else {
                lips = try mask([FaceGeometry.mouthOutline(Mouth(dials)!, sharpness: rest.sharpness)], group: 1)
                mouths[dials] = lips
            }
            if let known = eyes[look] { lids = known } else {
                lids = try mask((0..<2).map { side in
                    var eye = rest.eye
                    eye.openness = rest.eye.openness * look[side]
                    return FaceGeometry.eyeOutline(eye, mirrored: side == 1, sharpness: rest.sharpness)
                        .map { Point(x: $0.x + look[2], y: $0.y + look[3]) }
                }, group: 2)
                eyes[look] = lids
            }
            let pattern = zip(lips, lids).map { $0 | $1 }
            let identity = identities[pattern] ?? identities.count
            if identity == identities.count {
                identities[pattern] = identity
                patterns.append(contentsOf: pattern)
            }
            write(n == 0 ? "[" : ", [")
            for k in 11..<14 { write(OrderedJSON.pythonRepr(rounded(pose[at + k] * (Double.pi / 180), 6))); write(", ") }
            for k in 14..<19 { write(OrderedJSON.pythonRepr(rounded(pose[at + k], 5))); write(", ") }
            write("\(identity)]")
        }
        let edges = [bounds.left, bounds.top, bounds.right, bounds.bottom].map { OrderedJSON.pythonRepr(2 * $0 / FaceGeometry.unit) }
        var out = Data("""
        {"schema": "protoke.visor/1", "sampleRate": \(sampleRate), "fps": \(fps), "columns": \(columns), "rows": \(rows), \
        "stride": \(stride), "patternCount": \(identities.count), "patterns": "\(patterns.base64EncodedString())", "frames": [
        """.utf8)
        out.append(contentsOf: frames)
        out.append(contentsOf: "], \"bounds\": [\(edges.joined(separator: ", "))]}".utf8)
        return out
    }

    /// Python's `round(x, digits)`. Dividing the nearest integer by the power of
    /// ten is correctly rounded, so only near-ties need the exact decimal.
    static func rounded(_ x: Double, _ digits: Int) -> Double {
        let power = [1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6][digits]
        let scaled = x * power
        if abs(scaled) < 1e8, abs(abs(scaled - scaled.rounded(.down)) - 0.5) > 1e-6 {
            return scaled.rounded(.toNearestOrEven) / power
        }
        let value = Double(String(format: "%.\(digits)f", x))!
        return value == 0 && x.sign == .minus ? -0.0 : value
    }
}
