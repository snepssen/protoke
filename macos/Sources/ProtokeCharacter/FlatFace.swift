import Foundation
import ProtokeNumerics
import ProtokeProject

/// `face_render.face_motion` and `_draw`: the flat face as timed drawings.
/// Colour, glow, placement and the subtitle text itself are applied later.
struct FlatFace: Decodable {
    let duration, stepRate, motion, blink, tempo, phase, confidence: Double
    let seed, columns: Int
    let matrix, reduced, manualTempo: Bool
    let words: [Word]
    let vocals: Vocals?
    /// Pixels per face unit.
    let scale: Double

    func answer(_ resting: Face, poses: [Double]?) throws -> Data {
        guard stepRate.isFinite, duration.isFinite, duration < 86400, (1...1000).contains(columns), scale.isFinite else {
            throw CharacterError("The flat face request is out of range.")
        }
        let performing = try Visemes.sungSpans(words, vocals: vocals)
        let keys = try Visemes.keyframes(words, vocals: vocals, rest: resting.mouth)
        let blinks = Blinks(duration: duration, seed: seed, every: blink)
        let head = HeadMotion(tempo: tempo, beatPhase: phase, amount: motion, confidence: confidence, seed: seed)
        let shared = vocals?.evidence, fields = VisorMotion.fields
        let step = 1 / pyMax(4, stepRate)

        func pose(_ time: Double) -> ArraySlice<Double>? {
            guard let poses else { return nil }
            let i = min(poses.count / fields - 1, max(0, Int(even(time * 48))))
            return poses[(i * fields)..<((i + 1) * fields)]
        }
        func idleness(_ time: Double) -> Double {
            for (start, end) in performing where start - 0.5 <= time && time <= end + 0.5 {
                if time < start { return (start - time) / 0.5 }
                if time > end { return (time - end) / 0.5 }
                return 0
            }
            return 1
        }
        func movement(_ time: Double) -> [Double] {
            if let p = pose(time) { let at = p.startIndex; return [p[at + 14], p[at + 15], p[at + 13]] }
            if reduced { return [0, 0, 0] }
            if shared != nil {
                let (clock, amount) = vocals!.motion(time, tempo: head.tempo, phase: head.beatPhase, manual: manualTempo)
                return head.at(clock).map { $0 * amount }
            }
            let gain = 1.0 + (1.6 - 1.0) * idleness(time)
            return head.at(time).map { $0 * gain }
        }

        let bounds = FaceGeometry.matrixBounds(resting)
        func number(_ x: Double) -> String { String(Int(even(x * scale))) }
        func draw(_ shapes: [[Point]]) -> String {
            guard matrix else {
                return shapes.filter { $0.count >= 3 }.map { shape in
                    let points = shape.map { number($0.x) + " " + number($0.y) }
                    return "m " + points[0] + " l " + points.dropFirst().joined(separator: " ")
                }.joined(separator: " ")
            }
            func nonzero(_ v: Double) -> Double { v == 0 ? 1 : v }
            let height = nonzero(bounds.bottom - bounds.top), cell = nonzero(bounds.right - bounds.left) / Double(columns)
            let rows = max(1, Int(even(height / cell))), half = cell * 0.72 / 2
            var lit = [Bool](repeating: false, count: columns * rows)
            FaceGeometry.litCells(shapes, columns: columns, bounds: bounds) { column, row in lit[column * rows + row] = true }
            var parts: [String] = []
            for index in lit.indices where lit[index] {
                let x = bounds.left + (Double(index / rows) + 0.5) * cell
                let y = bounds.top + (Double(index % rows) + 0.5) * height / Double(rows)
                let (left, right, top, bottom) = (number(x - half), number(x + half), number(y - half), number(y + half))
                parts.append("m \(left) \(top) l \(right) \(top) \(right) \(bottom) \(left) \(bottom)")
            }
            return parts.joined(separator: " ")
        }

        struct State { var key: [Int], drawing: String, light: Int }
        var drawings: [String] = [], identities: [String: Int] = [:]
        var segments: [String] = [], state: State?, poseStart = 0.0
        func flush(_ end: Double) {
            guard let state, end - poseStart >= 0.005 else { return }
            let identity = identities[state.drawing] ?? drawings.count
            if identity == drawings.count { identities[state.drawing] = identity; drawings.append(state.drawing) }
            let numbers = [poseStart, end] + movement(poseStart) + movement(end)
            segments.append("[" + numbers.map(OrderedJSON.pythonRepr).joined(separator: ", ") + ", \(state.light), \(identity)]")
        }

        let segment = 0.12 * (matrix ? 4.0 : 1.0), buckets = matrix ? 10.0 : 24.0
        var hint = 0
        for index in 0..<(Int((pyMax(0, duration) / step).rounded(.up)) + 1) {
            let time = Double(index) * step
            var key: [Int], light = 24
            let shapes: () -> [[Point]]
            if let p = pose(time) {
                let at = p.startIndex, mouth = Mouth(Array(p[(at + 1)..<(at + 7)]))!
                key = mouth.values.map { Int(even($0 * buckets)) } + p[(at + 7)..<(at + 9)].map { Int(even($0 * 24)) }
                    + p[(at + 9)..<(at + 11)].map { Int(even($0 * 2)) }
                light = Int(even((p[at + 16] + p[at + 17]) * 12))
                shapes = {
                    (0..<2).map { side in
                        var eye = resting.eye
                        eye.openness = resting.eye.openness * p[at + 7 + side]
                        return FaceGeometry.eyeOutline(eye, mirrored: side == 1, sharpness: resting.sharpness)
                            .map { Point(x: $0.x + p[at + 9], y: $0.y + p[at + 10]) }
                    } + [FaceGeometry.mouthOutline(mouth, sharpness: resting.sharpness)]
                }
            } else {
                var eye = resting.eye
                eye.openness = resting.eye.openness * blinks.openness(time)
                let mouth = keys.isEmpty ? resting.mouth : Visemes.mouth(keys, time, &hint)
                key = ([eye.openness, eye.bow, eye.slant, eye.hook, eye.roundness, eye.weight] + mouth.values).map { Int(even($0 * buckets)) }
                if let shared, !reduced {
                    let levels = shared.light.values
                    light = Int(even(levels[min(levels.count - 1, max(0, vocals!.index(time)))] * 24))
                    if let state { light = max(state.light - 1, min(state.light + 1, light)) }
                }
                shapes = {
                    let sharpness = pyMax(0, pyMin(1, resting.sharpness)), moved = movement(time), extra = 1.7 - 1.0
                    let dx = moved[0] * 1000 * extra, dy = moved[1] * 1000 * extra * 0.5
                    var outline = FaceGeometry.mouthOutline(mouth, sharpness: sharpness)
                    if dx != 0 || dy != 0 { outline = outline.map { Point(x: $0.x + dx, y: $0.y + dy) } }
                    return [FaceGeometry.eyeOutline(eye, sharpness: sharpness), FaceGeometry.eyeOutline(eye, mirrored: true, sharpness: sharpness), outline]
                }
            }
            key.append(light)
            if state == nil || key != state!.key || time - poseStart >= segment {
                flush(time)
                state = State(key: key, drawing: draw(shapes()), light: light)
                poseStart = time
            }
        }
        flush(pyMax(duration, step))
        // Drawings hold only digits, signs, spaces and the letters m and l.
        return Data(("{\"segments\": [" + segments.joined(separator: ", ") + "], \"drawings\": [\""
            + drawings.joined(separator: "\", \"") + "\"]}").utf8)
    }
}
