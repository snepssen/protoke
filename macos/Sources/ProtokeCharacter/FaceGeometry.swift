import Foundation
import ProtokeNumerics

struct Point: Equatable { var x: Double, y: Double }

/// The dials of `face_shapes.Eye`, `Mouth` and `Face`.
public struct Eye: Sendable {
    public var openness, bow, slant, hook, roundness, weight: Double
    init?(_ v: [Double]) {
        guard v.count == 6 else { return nil }
        (openness, bow, slant, hook, roundness, weight) = (v[0], v[1], v[2], v[3], v[4], v[5])
    }
}

public struct Mouth: Sendable {
    public var width, aperture, curve, skew, jag, weight: Double
    init(_ width: Double, _ aperture: Double, _ curve: Double, _ skew: Double = 0, _ jag: Double = 0, _ weight: Double = 1) {
        (self.width, self.aperture, self.curve, self.skew, self.jag, self.weight) = (width, aperture, curve, skew, jag, weight)
    }
    init?(_ v: [Double]) {
        guard v.count == 6 else { return nil }
        self.init(v[0], v[1], v[2], v[3], v[4], v[5])
    }
}

public struct Face: Sendable {
    public var eye: Eye, mouth: Mouth, sharpness: Double
}

/// The outlines of `face_render.py`, in face units. Operations and their order
/// follow the Python, so every coordinate has the same bits.
enum FaceGeometry {
    static let unit = 1000.0
    static let eyeCentre = Point(x: 268, y: -132)
    static let eyeHalfWidth = 152.0, eyeThickness = 62.0, eyeClosedThickness = 17.0, eyeCaretRise = 112.0, eyeShutWidth = 0.86
    static let mouthCentreY = 126.0, mouthHalfWidth = 262.0, mouthAperture = 210.0, mouthThickness = 34.0, mouthCornerLift = 78.0

    /// CPython's two-argument `math.hypot`: scaled, with compensated squaring
    /// and one correction step. The C library's rounds differently at times.
    static func hypot(_ a: Double, _ b: Double) -> Double {
        let a = abs(a), b = abs(b), largest = max(a, b)
        if largest == 0 || !largest.isFinite { return largest }
        let scale = Double(sign: .plus, exponent: -(largest.exponent + 1), significand: 1)
        var sum = 1.0, low = 0.0, carry = 0.0
        func add(_ x: Double, _ y: Double) {
            let high = x * y
            low += (-high).addingProduct(x, y)
            let next = sum + high
            carry += high - (next - sum)
            sum = next
        }
        add(a * scale, a * scale)
        add(b * scale, b * scale)
        let h = (sum - 1.0 + (low + carry)).squareRoot()
        add(-h, h)
        return (h + (sum - 1.0 + (low + carry)) / (2.0 * h)) / scale
    }

    static func quadratic(_ start: Point, _ control: Point, _ end: Point, steps: Int = 14, sharpness: Double = 0) -> [Point] {
        (0...steps).map { step in
            let t = Double(step) / Double(steps), inverse = 1.0 - t
            func curve(_ a: Double, _ b: Double, _ c: Double) -> Double {
                let first = inverse * inverse * a, second = 2 * inverse * t * b
                return first + second + t * t * c
            }
            let curved = Point(x: curve(start.x, control.x, end.x), y: curve(start.y, control.y, end.y))
            if sharpness <= 0 { return curved }
            let (from, to, local) = t < 0.5 ? (start, control, t * 2.0) : (control, end, (t - 0.5) * 2.0)
            let straight = Point(x: from.x + (to.x - from.x) * local, y: from.y + (to.y - from.y) * local)
            return Point(x: curved.x + (straight.x - curved.x) * sharpness, y: curved.y + (straight.y - curved.y) * sharpness)
        }
    }

    static func stroke(_ points: [Point], _ thickness: (Int) -> Double) -> [Point] {
        let count = points.count
        guard count >= 2 else { return [] }
        var outer: [Point] = [], inner: [Point] = []
        outer.reserveCapacity(count * 2); inner.reserveCapacity(count)
        for i in 0..<count {
            let previous = points[max(0, i - 1)], following = points[min(count - 1, i + 1)]
            let dx = following.x - previous.x, dy = following.y - previous.y
            var length = hypot(dx, dy)
            if length == 0 { length = 1 }
            let nx = -dy / length, ny = dx / length, half = max(0.35, thickness(i) / 2.0), p = points[i]
            outer.append(Point(x: p.x + nx * half, y: p.y + ny * half))
            inner.append(Point(x: p.x - nx * half, y: p.y - ny * half))
        }
        outer.append(contentsOf: inner.reversed())
        return outer
    }

    static func taper(_ index: Int, of count: Int, peak: Double, tip: Double = 0.10, tail: Double = 0.90) -> Double {
        let fraction = Double(index) / Double(max(1, count - 1))
        let swell = sin(Double.pi * min(1.0, fraction * 0.78 + 0.06))
        let blend = tip + (1.0 - tip) * swell
        return max(0.6, peak * max(blend, tail * fraction))
    }

    static func oval(_ halfWidth: Double, _ halfHeight: Double, sharpness: Double) -> [Point] {
        (0..<30).map { step in
            let angle = 2.0 * Double.pi * Double(step) / 30, c = cos(angle), s = sin(angle)
            var x = halfWidth * c, y = halfHeight * s
            if sharpness > 0 {
                let sum = abs(c) + abs(s), edge = sum == 0 ? 1 : sum
                x += (x / edge - x) * sharpness
                y += (y / edge - y) * sharpness
            }
            return Point(x: x, y: y)
        }
    }

    static func eyeOutline(_ eye: Eye, mirrored: Bool = false, sharpness: Double = 0) -> [Point] {
        let openness = max(0.0, min(1.0, eye.openness))
        let shut = eyeHalfWidth * eyeShutWidth
        let half = shut + (eyeHalfWidth - shut) * openness
        let height = eyeCaretRise * 1.15 * openness
        let thickness = eyeClosedThickness + (eyeThickness - eyeClosedThickness) * openness * eye.weight
        func round() -> [Point] { oval(half * 0.68, max(eyeClosedThickness / 2.0, height * 0.92), sharpness: sharpness) }
        var outline: [Point]
        if eye.roundness >= 0.985 {
            outline = round()
        } else {
            let slant = eye.slant * height * 0.55, bow = eye.bow * height, hook = eye.hook * height * 0.75
            let tail = Point(x: half * 0.72, y: -bow * 0.55 - slant)
            var spine = quadratic(Point(x: -half, y: slant * 0.35), Point(x: -half * 0.18, y: -bow * 0.95), tail,
                                  steps: 12, sharpness: sharpness)
            if hook > 1.0 {
                spine += quadratic(tail, Point(x: half * 1.02, y: -bow * 0.30 - slant),
                                   Point(x: half * 0.86, y: hook - bow * 0.20 - slant), steps: 8, sharpness: sharpness).dropFirst()
            }
            outline = stroke(spine) { taper($0, of: spine.count, peak: thickness) }
            if eye.roundness > 0 { outline = morph(outline, round(), eye.roundness, count: 40) }
        }
        let sign = mirrored ? -1.0 : 1.0
        return outline.map { Point(x: eyeCentre.x * sign + $0.x * sign, y: eyeCentre.y + $0.y) }
    }

    static func lens(_ halfWidth: Double, _ aperture: Double, _ lift: Double, sharpness: Double, skew: Double) -> [Point] {
        (0..<30).map { step in
            let angle = 2.0 * Double.pi * Double(step) / 30, c = cos(angle), s = sin(angle)
            var x = halfWidth * c
            let ratio = halfWidth == 0 ? 0 : x / halfWidth
            var centre = mouthCentreY + lift * 0.75 - lift * 1.75 * ratio * ratio
            centre -= skew * ratio
            var y = centre + (aperture / 2.0) * s
            if sharpness > 0 {
                let sum = abs(c) + abs(s), edge = sum == 0 ? 1 : sum
                x += (x / edge - x) * sharpness
                y = centre + (y - centre) / edge * sharpness + (y - centre) * (1.0 - sharpness)
            }
            return Point(x: x, y: y)
        }
    }

    static func mouthOutline(_ mouth: Mouth, sharpness: Double = 0) -> [Point] {
        let half = mouthHalfWidth * max(0.05, mouth.width), aperture = mouthAperture * max(0.0, mouth.aperture)
        let lift = mouthCornerLift * mouth.curve, skew = mouthCornerLift * mouth.skew
        guard aperture < mouthThickness else { return lens(half, aperture, lift, sharpness: sharpness, skew: skew) }
        let left = Point(x: -half, y: mouthCentreY - lift + skew), right = Point(x: half, y: mouthCentreY - lift - skew)
        let spine = mouth.jag > 0.001 ? jagged(left, right, lift, mouth.jag, sharpness: sharpness)
            : quadratic(left, Point(x: 0, y: mouthCentreY + lift * 0.75), right, steps: 16, sharpness: sharpness)
        return stroke(spine) { _ in mouthThickness * mouth.weight }
    }

    static func jagged(_ left: Point, _ right: Point, _ lift: Double, _ amount: Double, sharpness: Double) -> [Point] {
        let span = right.x - left.x
        let points: [Point] = (0...4).map { step in
            let fraction = Double(step) / 4
            let base = left.y + (right.y - left.y) * fraction
            let swing = lift * 0.46 * amount * (step % 2 == 1 ? 1 : -1)
            let ends = lift * 0.55 * amount * (1.0 - abs(fraction - 0.5) * 2.0)
            return Point(x: left.x + span * fraction, y: base + lift * 0.45 + swing + ends)
        }
        var smoothed: [Point] = []
        for i in 0..<4 {
            let (a, b) = (points[i], points[i + 1])
            smoothed += quadratic(a, Point(x: (a.x + b.x) / 2, y: a.y), b, steps: 4, sharpness: sharpness).dropLast()
        }
        smoothed.append(points[4])
        return smoothed
    }

    static func resample(_ input: [Point], _ count: Int) -> [Point] {
        guard input.count >= 3 else { return input }
        var points = input
        var area = 0.0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            area += a.x * b.y - b.x * a.y
        }
        if area / 2.0 < 0 { points.reverse() }
        var start = 0
        for i in points.indices where (points[i].x, points[i].y) < (points[start].x, points[start].y) { start = i }
        let ordered = Array(points[start...] + points[..<start]), n = ordered.count
        var lengths: [Double] = [], total = 0.0
        for i in 0..<n {
            let a = ordered[i], b = ordered[(i + 1) % n]
            total += hypot(b.x - a.x, b.y - a.y)
            lengths.append(total)
        }
        if total <= 0 { return [Point](repeating: ordered[0], count: count) }
        var index = 0
        return (0..<count).map { step in
            let target = total * Double(step) / Double(count)
            while index < n - 1 && lengths[index] < target { index += 1 }
            let previous = index > 0 ? lengths[index - 1] : 0.0
            var span = lengths[index] - previous
            if span == 0 { span = 1 }
            let blend = (target - previous) / span, a = ordered[index], b = ordered[(index + 1) % n]
            return Point(x: a.x + (b.x - a.x) * blend, y: a.y + (b.y - a.y) * blend)
        }
    }

    static func morph(_ first: [Point], _ second: [Point], _ blend: Double, count: Int) -> [Point] {
        zip(resample(first, count), resample(second, count)).map {
            Point(x: $0.x + ($1.x - $0.x) * blend, y: $0.y + ($1.y - $0.y) * blend)
        }
    }

    struct Bounds { var left, top, right, bottom: Double }

    /// `matrix_bounds`: the fixed panel, from the widest the face gets. The open
    /// face is measured without the preset's sharpness, as Python does.
    static func matrixBounds(_ rest: Face) -> Bounds {
        var eye = rest.eye
        eye.openness = 1
        let open = Mouth(0.86, 1.00, 0.25)
        let points = eyeOutline(eye) + eyeOutline(eye, mirrored: true) + mouthOutline(open)
            + mouthOutline(rest.mouth, sharpness: rest.sharpness)
        let xs = points.map(\.x), ys = points.map(\.y)
        let (left, right, top, bottom) = (xs.min()!, xs.max()!, ys.min()!, ys.max()!)
        let pad = (right - left) * 0.04
        return Bounds(left: left - pad, top: top - pad, right: right + pad, bottom: bottom + pad)
    }

    /// `face_matrix.lit_cells`: each lit (column, row), by even-odd scanline.
    static func litCells(_ shapes: [[Point]], columns: Int, bounds: Bounds, _ light: (Int, Int) -> Void) {
        func nonzero(_ v: Double) -> Double { v == 0 ? 1 : v }
        let height = nonzero(bounds.bottom - bounds.top), cell = nonzero(bounds.right - bounds.left) / Double(max(1, columns))
        let rows = max(1, Int((height / cell).rounded(.toNearestOrEven)))
        var crossings: [Double] = []
        for row in 0..<rows {
            let y = bounds.top + (Double(row) + 0.5) * height / Double(rows)
            for shape in shapes {
                crossings.removeAll(keepingCapacity: true)
                for i in shape.indices {
                    let a = shape[i], b = shape[i + 1 == shape.count ? 0 : i + 1]
                    if (a.y <= y && y < b.y) || (b.y <= y && y < a.y) {
                        crossings.append(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y))
                    }
                }
                crossings.sort()
                for pair in stride(from: 0, to: crossings.count - 1, by: 2) {
                    let start = crossings[pair], end = crossings[pair + 1]
                    let first = max(0, Int((start - bounds.left) / cell)), last = min(columns, Int((end - bounds.left) / cell) + 1)
                    guard first < last else { continue }
                    for column in first..<last {
                        let centre = bounds.left + (Double(column) + 0.5) * cell
                        if start <= centre && centre <= end { light(column, row) }
                    }
                }
            }
        }
    }
}
