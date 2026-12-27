import Foundation
import ProtokeNumerics

/// The Auto Director's generated pictures: gradients, line motifs, soft light,
/// the voice glyph and the reading panel (`director.backdrop` and the others).
///
/// A picture already in the cache is never drawn again, so a saved look keeps
/// the very file it was approved with. Channels are computed in the precision
/// NumPy uses; single-precision sine and exponential may round differently, by
/// one step of 255 at most.
public enum DirectorImages {
    struct Picture {
        let width, height: Int
        var pixels: [UInt8]
        init(_ width: Int, _ height: Int) {
            (self.width, self.height) = (width, height)
            pixels = [UInt8](repeating: 0, count: width * height * 4)
        }
        mutating func set(_ i: Int, _ rgb: (Double, Double, Double), _ alpha: Double) {
            for (channel, value) in [rgb.0, rgb.1, rgb.2, alpha].enumerated() { pixels[i * 4 + channel] = UInt8(max(0, min(255, value * 255 + 0.5))) }
        }
    }

    /// Draws one of the assets `DirectorCompiler` asks for.
    public static func draw(_ asset: PyValue) throws {
        guard let path = asset["path"]?.string, let function = asset["function"]?.string, let a = asset["arguments"]?.listValue else { throw DirectorError("A picture has no description.") }
        func int(_ i: Int) throws -> Int {
            guard a.indices.contains(i), let value = a[i].number, abs(value) < 1e15 else { throw DirectorError("A picture's description is damaged.") }
            return Int(value)
        }
        func side(_ i: Int) throws -> Int {
            let value = try int(i)
            guard (1...8192).contains(value) else { throw DirectorError("A picture's size is out of range.") }
            return value
        }
        func colours(_ i: Int, _ count: Int) throws -> [[Double]] {
            let rows = a.indices.contains(i) ? a[i].listValue?.map { $0.listValue?.compactMap(\.number) ?? [] } ?? [] : []
            guard rows.count >= count, rows.allSatisfy({ $0.count == 3 }) else { throw DirectorError("A picture's colours are damaged.") }
            return rows
        }
        let picture: Picture
        switch function {
        case "backdrop": picture = try backdrop(colours(0, 4), int(1), side(2), side(3))
        case "motif_image", "motif":
            guard a.count > 4, let kind = a[0].string else { throw DirectorError("A picture's description is damaged.") }
            picture = try motif(kind, colours(1, 4), int(2), side(3), side(4), unit: a.count > 5 && !a[5].isNone ? a[5].number : nil, clearCentre: a.count > 6 && a[6].truthy)
        case "glyph_image", "glyph": picture = try glyph(colours(0, 4), side(1), side(2))
        case "soft_light": picture = softLight()
        case "slate": picture = slate()
        case "beam": picture = beam()
        default: throw DirectorError("There is no picture called \(function).")
        }
        let target = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png(picture).write(to: target, options: .atomic)
    }

    // MARK: Pictures

    private static func square(_ v: Float) -> Float { v * v }
    private static func clip(_ v: Float) -> Float { min(1, max(0, v)) }
    /// Python's `value % 1`.
    private static func fraction(_ v: Float) -> Float { let r = fmodf(v, 1); return r < 0 ? r + 1 : r }
    private static func line(_ distance: Float, _ width: Double) -> Float { expf(-square(distance / Float(width))) }

    private static func backdrop(_ palette: [[Double]], _ seed: Int, _ w: Int, _ h: Int) -> Picture {
        var rng = NumPyRandom(seed: UInt64(seed)), picture = Picture(w, h)
        let (a, b, light) = (palette[0], palette[1], palette[3])
        let down = Float(cos(Double(seed))), across = Float(sin(Double(seed)))
        let pools = (0..<3).map { _ in (Float(rng.uniform(-0.8, 0.8)), Float(rng.uniform(-0.45, 0.45)), rng.uniform(0.25, 0.7)) }
        for row in 0..<h {
            let y = (Float(row) - Float(Double(h) / 2)) / Float(h)
            for column in 0..<w {
                let x = (Float(column) - Float(Double(w) / 2)) / Float(h)
                let t = clip(0.5 + 0.6 * (y * down + x * across * 0.4)), rest = 1 - t
                var c = (a[0] * Double(rest) + b[0] * Double(t), a[1] * Double(rest) + b[1] * Double(t), a[2] * Double(rest) + b[2] * Double(t))
                for (cx, cy, r) in pools {
                    let pool = Double(expf(-(square(x - cx) + square(y - cy)) / Float(2 * r * r)) * 0.18)
                    c = (c.0 + pool * (light[0] - c.0), c.1 + pool * (light[1] - c.1), c.2 + pool * (light[2] - c.2))
                }
                let grain = 0.012 * rng.normal()
                picture.set(row * w + column, (c.0 + grain, c.1 + grain, c.2 + grain), 1)
            }
        }
        return picture
    }

    private static let spinning: Set<String> = ["rings", "arcs", "rays", "rays-soft", "orbs", "petals", "shards"]

    private static func motif(_ kind: String, _ palette: [[Double]], _ seed: Int, _ w: Int, _ h: Int, unit given: Double?, clearCentre: Bool) -> Picture {
        var rng = NumPyRandom(seed: UInt64(seed)), picture = Picture(w, h)
        let unit = given.flatMap { $0 == 0 ? nil : $0 } ?? Double(h), s = Float(seed), half = Double(w) / unit / 2
        let light = (0..<3).map { palette[3][$0] * 0.6 + palette[2][$0] * 0.4 }, colour = (light[0], light[1], light[2])
        typealias Shade = (_ x: Float, _ y: Float) -> Float
        func radius(_ x: Float, _ y: Float) -> Float { (x * x + y * y).squareRoot() }
        /// The brightest of several shapes.
        func brightest(_ shapes: [Shade]) -> Shade { { x, y in shapes.reduce(0) { max($0, $1(x, y)) } } }
        func spot(_ cx: Double, _ cy: Double, _ size: Double, _ strength: Double) -> Shade {
            { x, y in expf(-(square(x - Float(cx)) + square(y - Float(cy))) / Float(2 * size * size)) * Float(strength) }
        }
        let shade: Shade
        switch kind {
        case "rings":
            let shift = Float(Double(seed % 7) * 0.1)
            shade = { x, y in let r = radius(x, y); return r < 0.95 ? line(abs(fraction(r * 9 + shift) - 0.5) - 0, 0.035) : 0 }
        case "arcs": shade = { x, y in let r = radius(x, y); return sinf(atan2f(y, x) * 3 + r * 4 + s) > 0.2 && r < 0.9 ? line(fraction(r * 5) - 0.5, 0.025) : 0 }
        case "rays", "rays-soft":
            let n: Float = kind == "rays" ? 16 : 9, strength: Float = kind == "rays" ? 1 : 0.55
            shade = { x, y in clip(cosf(atan2f(y, x) * n + s) * 1.2 - 0.6) * clip(1.1 - radius(x, y)) * strength }
        case "stripes": shade = { x, y in line(fraction((x * Float(cos(0.6)) + y * Float(sin(0.6))) * 7) - 0.5, 0.12) }
        case "zigzag": shade = { x, y in line(fraction((y + 0.07 * abs(fraction(x * 6) - 0.5)) * 8) - 0.5, 0.06) }
        case "grid": shade = { x, y in max(line(fraction(x * 8) - 0.5, 0.012), line(fraction(y * 8) - 0.5, 0.012)) * 0.6 }
        case "grid-perspective":
            shade = { x, y in
                guard y > -0.05 else { return 0 }
                let depth = 0.25 / max(y - -0.05, 1e-3)
                return max(line(fraction(depth * 2) - 0.5, 0.05), line(fraction(x * depth * 2) - 0.5, 0.05)) * clip((y - -0.05) * 3)
            }
        case "lines": shade = { _, y in line(fraction(y * 3 + 0.5) - 0.5, 0.004) * 0.7 }
        case "frame", "border-glow":
            let (right, bottom) = (Float(half), Float(Double(h) / unit / 2))
            shade = { x, y in let e = max(min(right - abs(x), bottom - abs(y)), 0); return 0.9 * expf(-e / 0.012) + 0.35 * expf(-e / 0.06) }
        case "bokeh":
            shade = brightest((0..<26).map { _ in
                let cx = Float(rng.uniform(-0.9, 0.9) * Double(w) / unit / 2 * 1.05), cy = Float(rng.uniform(-0.5, 0.5)), size = Float(rng.uniform(0.02, 0.07)), strength = Float(rng.uniform(0.25, 0.6))
                return { x, y in
                    let d = (square(x - cx) + square(y - cy)).squareRoot() / size
                    return clip((1 - d) * 6) * (0.55 + 0.45 * clip(d * 1.2)) * strength
                }
            })
        case "light-leak":
            shade = brightest((0..<2).map { _ in
                let cx = rng.either(-1, 1) * half * 1.05, cy = rng.either(-1, 1) * 0.55
                return spot(cx, cy, rng.uniform(0.35, 0.6), rng.uniform(0.35, 0.55))
            })
        case "orbs": shade = brightest((0..<14).map { _ in spot(rng.uniform(-0.9, 0.9), rng.uniform(-0.5, 0.5), rng.uniform(0.03, 0.12), rng.uniform(0.4, 0.9)) })
        case "petals":
            shade = brightest((0..<18).map { _ in
                let cx = Float(rng.uniform(-0.9, 0.9)), cy = Float(rng.uniform(-0.5, 0.5)), size = rng.uniform(0.02, 0.05), angle = rng.uniform(0, 6.3)
                let (c, d) = (Float(cos(angle)), Float(sin(angle)))
                return { x, y in
                    let u = (x - cx) * c + (y - cy) * d, v = -(x - cx) * d + (y - cy) * c
                    return clip(1 - square(u / Float(2 * size)) - square(v / Float(size))) * 0.8
                }
            })
        case "waves":
            shade = brightest((0..<5).map { k in
                let lower = Float(Double(k) * 0.09), often = Float(5 + k), later = Float(k)
                return { x, y in
                    let phase: Float = x * often + s + later
                    let distance: Float = y - 0.25 + lower - 0.03 * sinf(phase)
                    return line(distance, 0.006)
                }
            })
        case "shards":
            shade = brightest((0..<9).map { _ in
                let angle = rng.uniform(0, 6.3), shift = Float(rng.uniform(-0.4, 0.4)), length = Float(rng.uniform(0.1, 0.5))
                let (c, d) = (Float(cos(angle)), Float(sin(angle)))
                return { x, y in abs(x * -d + y * c) < length ? line(x * c + y * d - shift, 0.004) : 0 }
            })
        default: shade = { _, _ in 0 }
        }
        let clear = clearCentre && kind != "frame" && kind != "border-glow", round = spinning.contains(kind) && w == h
        let rim = Double(w) / 2 / unit
        for row in 0..<h {
            let y = (Float(row) - Float(Double(h) / 2)) / Float(unit)
            for column in 0..<w {
                let x = (Float(column) - Float(Double(w) / 2)) / Float(unit)
                var a = shade(x, y)
                if clear { a *= clip(((square(x / Float(max(half, 1e-3))) + square(y / 0.5)).squareRoot() - 0.6) / 0.35) }
                if round { a *= clip((Float(rim) - radius(x, y)) / Float(0.12 * rim)) }
                picture.set(row * w + column, colour, Double(clip(a)))
            }
        }
        return picture
    }

    private static func glyph(_ palette: [[Double]], _ w: Int, _ h: Int) -> Picture {
        var picture = Picture(w, h)
        for row in 0..<h {
            for column in 0..<w {
                let x = (Float(column) - Float(Double(w) / 2)) / Float(h), y = (Float(row) - Float(Double(h) / 2)) / Float(h)
                let r = (x * x + y * y).squareRoot(), angle = atan2f(y, x)
                var a: Float = 0
                for (k, ring) in [0.08, 0.14, 0.21].enumerated() where cosf(angle * Float(3 + k) + Float(k)) > -0.2 { a = max(a, line(r - Float(ring), 0.008)) }
                picture.set(row * w + column, (palette[3][0], palette[3][1], palette[3][2]), Double(max(a, line(r, 0.03))))
            }
        }
        return picture
    }

    private static func softLight() -> Picture {
        var picture = Picture(128, 128)
        for row in 0..<128 {
            for column in 0..<128 {
                let x = Double(column) * (2.0 / 127) - 1, y = Double(row) * (2.0 / 127) - 1
                picture.set(row * 128 + column, (1, 1, 1), pow(max(0, 1 - x * x - y * y), 3))
            }
        }
        return picture
    }

    /// A stage light seen from its lamp, which is the centre of the picture: it turns around the lamp.
    private static func beam() -> Picture {
        let side = 1024
        var picture = Picture(side, side)
        for row in side / 2..<side {
            for column in 0..<side {
                let x = (Double(column) - 511.5) / 511.5, y = (Double(row) - 511.5) / 511.5, r = (x * x + y * y).squareRoot()
                let turn = atan2(x, y) / 0.14, core = atan2(x, y) / 0.045
                picture.set(row * side + column, (1, 1, 1), (0.72 * exp(-turn * turn) + 0.28 * exp(-core * core)) * pow(max(0, 1 - r), 0.8) * min(1, r * 14))
            }
        }
        return picture
    }

    private static func slate() -> Picture {
        var picture = Picture(384, 256)
        func step(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v * 255 + 0.5))) }
        for row in 0..<256 {
            for column in 0..<384 {
                let x = abs((Double(column) - 191.5) / 191.5), y = abs((Double(row) - 127.5) / 127.5)
                let a = min(1, max(0, (1 - pow(pow(x, 4) + pow(y, 4), 0.25)) / 0.39)), i = (row * 384 + column) * 4
                for (channel, value) in [Float(0.026), 0.031, 0.048, Float(a * a * (3 - 2 * a))].enumerated() { picture.pixels[i + channel] = step(value) }
            }
        }
        return picture
    }

    // MARK: PNG

    private static func png(_ picture: Picture) throws -> Data { try png(picture.width, picture.height, picture.pixels) }

    /// An RGBA picture as a PNG file.
    package static func png(_ width: Int, _ height: Int, _ pixels: [UInt8]) throws -> Data {
        var raw = Data(capacity: pixels.count + height)
        for row in 0..<height { raw.append(0); raw.append(contentsOf: pixels[row * width * 4..<(row + 1) * width * 4]) }
        func big(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(value >> $0 & 0xff) } }
        var file = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        func chunk(_ name: String, _ body: Data) {
            let content = Data(name.utf8) + body
            file.append(contentsOf: big(body.count)); file.append(content); file.append(contentsOf: big(Int(checksum(content))))
        }
        chunk("IHDR", Data(big(width) + big(height) + [8, 6, 0, 0, 0]))
        chunk("IDAT", try compressed(raw))
        chunk("IEND", Data())
        return file
    }

    private static let table: [UInt32] = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xedb88320 ^ c >> 1 : c >> 1 } }
    private static func checksum(_ data: Data) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in ~bytes.reduce(UInt32(0xffff_ffff)) { table[Int(($0 ^ UInt32($1)) & 0xff)] ^ $0 >> 8 } }
        }
    }

    /// A zlib stream. Where Foundation cannot compress, the data is stored as it is.
    private static func compressed(_ raw: Data) throws -> Data {
        var a: UInt32 = 1, b: UInt32 = 0, count = 0
        raw.withUnsafeBytes { bytes in
            for byte in bytes {
                a += UInt32(byte); b += a; count += 1
                if count == 5000 { a %= 65521; b %= 65521; count = 0 }
            }
        }
        var out = Data([0x78, 0x9C])
        #if canImport(Darwin)
        out.append(try (raw as NSData).compressed(using: .zlib) as Data)
        #else
        var start = raw.startIndex
        repeat {
            let end = min(raw.endIndex, start + 65535), length = end - start
            out.append(contentsOf: [end == raw.endIndex ? 1 : 0, UInt8(length & 0xff), UInt8(length >> 8), UInt8(~length & 0xff), UInt8(~length >> 8 & 0xff)])
            out.append(raw[start..<end])
            start = end
        } while start < raw.endIndex
        #endif
        let sum = (b % 65521) << 16 | a % 65521
        out.append(contentsOf: [24, 16, 8, 0].map { UInt8(sum >> UInt32($0) & 0xff) })
        return out
    }
}
