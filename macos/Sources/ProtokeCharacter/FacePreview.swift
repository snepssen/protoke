import Foundation
import ProtokeNumerics

/// `face_preview.frames`: the looping idle the face editor shows. It draws with
/// the renderer's own geometry, so the editor cannot disagree with the video.
public enum FacePreview {
    public struct Frame: Sendable {
        /// Whole face units.
        public let shapes: [[(x: Int, y: Int)]]
        public let offset: (x: Double, y: Double)
        public let tilt: Double
    }

    public static let framesPerSecond = 20, unit = 1000.0
    private static let seconds = 3.2, blinkAt = 0.62, blinkSeconds = 0.16
    private static let cycle = ["rest", "eh", "ah", "oh", "oo", "ee", "rest"]

    public static func frames(eye: [Double], mouth: [Double], sharpness: Double, matrix: Bool, columns: Int, motion: Double) -> [Frame]? {
        guard let eye = Eye(eye), let mouth = Mouth(mouth), sharpness.isFinite, motion.isFinite, (1...1000).contains(columns) else { return nil }
        let face = Face(eye: eye, mouth: mouth, sharpness: sharpness), bounds = FaceGeometry.matrixBounds(face)
        let head = HeadMotion(tempo: 100, beatPhase: 0, amount: motion, confidence: 2.5, seed: 20_260_906)
        let count = max(1, Int(seconds * Double(framesPerSecond))), hard = pyMax(0, pyMin(1, sharpness))

        func shapes(_ eye: Eye, _ mouth: Mouth, _ dx: Double, _ dy: Double) -> [[Point]] {
            var lips = FaceGeometry.mouthOutline(mouth, sharpness: hard)
            if dx != 0 || dy != 0 { lips = lips.map { Point(x: $0.x + dx, y: $0.y + dy) } }
            let outlines = [FaceGeometry.eyeOutline(eye, sharpness: hard), FaceGeometry.eyeOutline(eye, mirrored: true, sharpness: hard), lips]
            return matrix ? cells(outlines, columns, bounds) : outlines
        }

        // The middle of everything the loop draws: a middle per frame would
        // make the face drift whenever the mouth opened.
        var low = Double.infinity, high = -Double.infinity
        for step in 0..<count {
            for point in shapes(eye, mouthAt(step, count, face.mouth), 0, 0).joined() {
                low = pyMin(low, point.y)
                high = pyMax(high, point.y)
            }
        }
        let centre = low <= high ? (low + high) / 2 : 0

        return (0..<count).map { step in
            let time = Double(step) * seconds / Double(count), gap = abs(time - seconds * blinkAt), half = blinkSeconds / 2
            var blinking = eye
            blinking.openness = eye.openness * (gap < half ? pyMin(1, gap / half) : 1)
            let moved = head.at(time), extra = 1.7 - 1.0
            let drawn = shapes(blinking, mouthAt(step, count, face.mouth), moved[0] * unit * extra, moved[1] * unit * extra * 0.5)
            return Frame(shapes: drawn.map { $0.map { (pyRoundInt($0.x), pyRoundInt($0.y - centre)) } },
                         offset: (pyRound(moved[0] * unit, 1), pyRound(moved[1] * unit, 1)), tilt: pyRound(moved[2], 2))
        }
    }

    private static func mouthAt(_ step: Int, _ count: Int, _ rest: Mouth) -> Mouth {
        let fraction = Double(step) / Double(max(1, count - 1)), span = 1.0 / Double(cycle.count - 1)
        let index = min(Int(fraction / span), cycle.count - 2), local = (fraction - Double(index) * span) / span
        func target(_ key: String) -> Mouth { key == "rest" ? rest : Visemes.shapes[key]! }
        let a = target(cycle[index]).values, b = target(cycle[index + 1]).values, blend = local * local * (3.0 - 2.0 * local)
        return Mouth(zip(a, b).map { $0 + ($1 - $0) * blend })!
    }

    /// `face_matrix.matrix_shapes`, column by column.
    private static func cells(_ shapes: [[Point]], _ columns: Int, _ bounds: FaceGeometry.Bounds) -> [[Point]] {
        func nonzero(_ v: Double) -> Double { v == 0 ? 1 : v }
        let height = nonzero(bounds.bottom - bounds.top), cell = nonzero(bounds.right - bounds.left) / Double(columns)
        let rows = max(1, Int(even(height / cell))), half = cell * 0.72 / 2
        var lit = [Bool](repeating: false, count: columns * rows)
        FaceGeometry.litCells(shapes, columns: columns, bounds: bounds) { column, row in lit[column * rows + row] = true }
        return lit.indices.filter { lit[$0] }.map { index in
            let x = bounds.left + (Double(index / rows) + 0.5) * cell, y = bounds.top + (Double(index % rows) + 0.5) * height / Double(rows)
            return [Point(x: x - half, y: y - half), Point(x: x + half, y: y - half), Point(x: x + half, y: y + half), Point(x: x - half, y: y + half)]
        }
    }
}
