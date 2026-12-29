import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// A picture as the stage needs it: at the size of the frame, with how far its parts may move, and where light is painted in it.
///
/// The picture itself always fills its frame and is never made smaller for an effect. What the analysis is not sure of stays still and dark.
struct StageArtwork {
    static let version = 3
    /// A lamp or window painted in the picture: its place and size as fractions of the frame, its own colour, and how clearly it stands out.
    struct Lamp { let x, y, width, height: Double, colour: [Double], strength: Double }
    struct Files { let art, regions, matte, letters: String }

    let files: Files
    let lamps: [Lamp]
    /// Two places in an open, dark sky, left and right, and their height. Nil where there is none.
    let sky: (left: Double, right: Double, y: Double)?
    /// The grounds of up to two subjects that may breathe a little.
    let pivots: [(x: Double, y: Double)]
    /// From 0 for black to 1.
    let brightness: Double
    /// Its lettering as boxes in the frame (left, top, right, bottom), and how much of the frame's height the picture takes.
    let letters: [[Double]], tall: Double

    static func make(_ artwork: PyValue, cover: String, layout: PyDict, format: VideoFormat, cache: String, ffmpeg: String) throws -> StageArtwork {
        let plate = artwork["protection"]?["plate"]?.ifTruthy?.string ?? cover, frame = layout["artFrame"]?.listValue?.compactMap(\.number) ?? [0, 0, 1, 1]
        let stamp = FileStamp(URL(fileURLWithPath: plate))
        let file: [PyValue] = [.str(plate), .int(Int(stamp?.size ?? 0)), .int(Int(stamp?.modified ?? 0)), artwork["assetIdentity"] ?? .none]
        let place: [PyValue] = [.list(frame.map(PyValue.float)), .int(format.width), .int(format.height)]
        let found: [PyValue] = [artwork["protection"]?["text"] ?? .none, artwork["subject"] ?? .none]
        let key = MusicEvidence.key(["stage", .int(version)] + file + place + found).prefix(24)
        let folder = "\(cache)/stage-\(key)", report = folder + "/stage.json"
        let files = Files(art: folder + "/art.png", regions: folder + "/regions.png", matte: folder + "/matte.png", letters: folder + "/letters.png")
        if let known = FileManager.default.contents(atPath: report).flatMap({ try? PyValue.parse($0) }), [files.art, files.regions, files.matte, files.letters].allSatisfy(TrackDiscovery.isFile) { return StageArtwork(files, known, artwork, frame) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let made = try Maker(artwork, plate, frame, format, folder, ffmpeg).run(files)
        try writeAtomically(made.dumped(), toPath: report)
        return StageArtwork(files, made, artwork, frame)
    }

    /// Lettering as boxes in the frame.
    ///
    /// The detector sometimes takes a pattern, such as spotted fur, for one enormous letter. Nothing written is that tall,
    /// and believing it would hold the whole picture still.
    static func letters(_ artwork: PyValue, _ frame: [Double]) -> [[Double]] {
        (artwork["protection"]?["text"]?.listValue ?? []).compactMap { polygon -> [Double]? in
            let points = (polygon.listValue ?? []).compactMap { $0.listValue?.compactMap(\.number) }.filter { $0.count >= 2 }.map { (frame[0] + $0[0] * frame[2], frame[1] + $0[1] * frame[3]) }
            guard !points.isEmpty, points.map(\.1).max()! - points.map(\.1).min()! < 0.4 * frame[3] else { return nil }
            return [points.map(\.0).min()!, points.map(\.1).min()!, points.map(\.0).max()!, points.map(\.1).max()!]
        }
    }

    private init(_ files: Files, _ found: PyValue, _ artwork: PyValue, _ frame: [Double]) {
        self.files = files
        letters = Self.letters(artwork, frame)
        tall = min(1, frame[3])
        func numbers(_ value: PyValue?) -> [Double] { value?.listValue?.compactMap(\.number) ?? [] }
        lamps = (found["lamps"]?.listValue ?? []).map { row in
            Lamp(x: row["x"]!.number!, y: row["y"]!.number!, width: row["width"]!.number!, height: row["height"]!.number!, colour: numbers(row["colour"]), strength: row["strength"]!.number!)
        }
        let open = numbers(found["sky"])
        sky = open.count == 3 ? (open[0], open[1], open[2]) : nil
        pivots = (found["pivots"]?.listValue ?? []).map { let p = numbers($0); return (p[0], p[1]) }
        brightness = found["brightness"]?.number ?? 0.5
    }

    // MARK: Shapes

    /// How far each marked place is from the nearest unmarked one (Felzenszwalb and Huttenlocher).
    static func distances(_ mask: [Bool], _ size: ArtworkAnalysis.Size) -> [Double] {
        let w = size.width, h = size.height, far = 1e12
        guard mask.contains(false) else { return [Double](repeating: 1e6, count: mask.count) }
        @Sendable func pass(_ f: [Double]) -> [Double] {
            let n = f.count
            var hull = [Int](repeating: 0, count: n), edge = [Double](repeating: 0, count: n + 1), k = 0, out = f
            edge[0] = -.infinity; edge[1] = .infinity
            for q in 1..<max(1, n) {
                func meets(_ p: Int) -> Double { ((f[q] + Double(q * q)) - (f[p] + Double(p * p))) / Double(2 * q - 2 * p) }
                var s = meets(hull[k])
                while s <= edge[k] { k -= 1; s = meets(hull[k]) }
                k += 1
                (hull[k], edge[k], edge[k + 1]) = (q, s, .infinity)
            }
            k = 0
            for q in 0..<n {
                while edge[k + 1] < Double(q) { k += 1 }
                let away = Double(q - hull[k])
                out[q] = away * away + f[hull[k]]
            }
            return out
        }
        let columns = Slots<[Double]>(w), rows = Slots<[Double]>(h)
        DispatchQueue.concurrentPerform(iterations: w) { x in columns[x] = pass((0..<h).map { mask[$0 * w + x] ? far : 0 }) }
        let across = columns.values.map { $0! }
        DispatchQueue.concurrentPerform(iterations: h) { y in rows[y] = pass((0..<w).map { across[$0][y] }).map { $0.squareRoot() } }
        return rows.values.flatMap { $0! }
    }

    /// Parts of a mask that hang together, by number, and their sizes. Unmarked places have -1.
    static func components(_ mask: [Bool], _ size: ArtworkAnalysis.Size) -> (labels: [Int], counts: [Int]) {
        let w = size.width
        var labels = [Int](repeating: -1, count: mask.count), counts: [Int] = [], open: [Int] = []
        for start in mask.indices where mask[start] && labels[start] < 0 {
            let id = counts.count
            counts.append(0); labels[start] = id; open = [start]
            while let i = open.popLast() {
                counts[id] += 1
                for (j, isInside) in [(i - 1, i % w > 0), (i + 1, i % w < w - 1), (i - w, i >= w), (i + w, i + w < mask.count)] where isInside && mask[j] && labels[j] < 0 { labels[j] = id; open.append(j) }
            }
        }
        return (labels, counts)
    }

    private struct Maker {
        typealias Size = ArtworkAnalysis.Size
        let artwork: PyValue, plate, folder, ffmpeg: String, frame: [Double], full: Size

        init(_ artwork: PyValue, _ plate: String, _ frame: [Double], _ format: VideoFormat, _ folder: String, _ ffmpeg: String) {
            (self.artwork, self.plate, self.frame, self.folder, self.ffmpeg) = (artwork, plate, frame, folder, ffmpeg)
            full = Size(width: format.width, height: format.height)
        }

        /// The picture where its frame puts it. Around a picture of another shape lies its own blurred, dimmed colour.
        private func filter(_ size: Size, surrounds: Bool) -> String {
            var w = max(2, pyRoundInt(frame[2] * Double(size.width))), h = max(2, pyRoundInt(frame[3] * Double(size.height)))
            let x = pyRoundInt(frame[0] * Double(size.width)), y = pyRoundInt(frame[1] * Double(size.height))
            // A side that fills the frame fills it to the last pixel.
            if x <= 0, frame[0] + frame[2] > 0.999 { w = max(w, size.width - x) }
            if y <= 0, frame[1] + frame[3] > 0.999 { h = max(h, size.height - y) }
            let scaled = "scale=\(w):\(h):flags=lanczos,setsar=1"
            if x <= 0, y <= 0, w + x >= size.width, h + y >= size.height { return "[0:v]format=rgba,\(scaled),crop=\(size.width):\(size.height):\(-x):\(-y)" }
            if surrounds {
                return "[0:v]format=rgba,split[a][b];[a]scale=\(size.width):\(size.height):force_original_aspect_ratio=increase,crop=\(size.width):\(size.height),gblur=sigma=\(max(4, size.short / 18)),"
                    + "eq=brightness=-0.10:saturation=0.85,format=rgba,setsar=1[c];[b]\(scaled)[d];[c][d]overlay=\(x):\(y)"
            }
            // Only what lies outside the frame is cut; the rest is empty.
            return "[0:v]format=rgba,\(scaled),pad=\(max(size.width, w + 2 * max(0, x))):\(max(size.height, h + 2 * max(0, y))):\(max(0, x)):\(max(0, y)):color=black@0,crop=\(size.width):\(size.height):\(max(0, -x)):\(max(0, -y))"
        }

        private func pixels(_ path: String, _ size: Size, surrounds: Bool) throws -> [UInt8] {
            let target = folder + "/.decoded-\(UUID().uuidString)"
            defer { try? FileManager.default.removeItem(atPath: target) }
            do {
                try HelperProcess(URL(fileURLWithPath: ffmpeg), ["-v", "error", "-i", path, "-filter_complex", filter(size, surrounds: surrounds) + "[out]", "-map", "[out]", "-frames:v", "1",
                                                                 "-f", "rawvideo", "-pix_fmt", "rgba", "-y", "file:" + target], timeout: 30).runAndWait()
            } catch { throw PreparedState.Unsupported("The artwork cannot be read.") }
            let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: target)))
            guard bytes.count == size.count * 4 else { throw PreparedState.Unsupported("The artwork cannot be read.") }
            return bytes
        }

        private func alpha(_ path: String?, _ size: Size) throws -> [Float] {
            guard let path, TrackDiscovery.isFile(path) else { return [Float](repeating: 0, count: size.count) }
            let bytes = try pixels(path, size, surrounds: false)
            return Planes.make(size.count) { Float(bytes[$0 * 4 + 3]) / 255 }
        }

        func run(_ files: Files) throws -> PyValue {
            let bytes = try pixels(plate, full, surrounds: true)
            let opaque = Planes.interleaved(full.count) { i, c in c < 3 ? bytes[i * 4 + c] : 255 }
            try DirectorImages.png(full.width, full.height, opaque).write(to: URL(fileURLWithPath: files.art), options: .atomic)
            let half = Size(width: full.width / 2, height: full.height / 2), subject = try alpha(artwork["subject"]?.string, half), kept = try alpha(artwork["protection"]?["overlay"]?.string, half)
            let boxes = StageArtwork.letters(artwork, frame)
            let pivots = try regions(half, subject, kept, boxes, files)
            let small = Size(width: max(2, full.width / 4), height: max(2, full.height / 4)), picture = Planes.make(small.count) { i -> SIMD3<Float> in
                var sum = SIMD3<Float>.zero
                let x = i % small.width * 4, y = i / small.width * 4
                for dy in 0..<4 { for dx in 0..<4 { let at = (min(full.height - 1, y + dy) * full.width + min(full.width - 1, x + dx)) * 4; sum += SIMD3(Float(bytes[at]), Float(bytes[at + 1]), Float(bytes[at + 2])) } }
                return sum / (16 * 255)
            }
            let light = picture.map { $0.x * 0.2126 + $0.y * 0.7152 + $0.z * 0.0722 }, bright = Double(light.reduce(0, +)) / Double(light.count)
            let far = Planes.make(small.count) { i -> Float in subject[min(half.count - 1, (i / small.width * 2) * half.width + i % small.width * 2)] }
            return .dict(PyDict([("lamps", .list(lamps(picture, light, small, far, boxes, bright))), ("sky", sky(picture, light, small, far, boxes, bright)),
                                 ("pivots", .list(pivots.map { [.float($0.x), .float($0.y)] })), ("brightness", .float(pyRound(bright, 4)))]))
        }

        // MARK: Movement

        /// Writes the regions (how far each subject may move, and how much light lettering takes) and the matte (subject, lettering, the subject seen broadly).
        private func regions(_ size: Size, _ subject: [Float], _ kept: [Float], _ boxes: [[Double]], _ files: Files) throws -> [(x: Double, y: Double)] {
            let w = size.width, h = size.height, n = size.count, unit = Double(size.short) / 1080
            var free = [Bool](repeating: true, count: n)
            let room = 12 * unit
            for box in boxes {
                let x0 = max(0, Int(box[0] * Double(w) - room)), x1 = min(w, Int((box[2] * Double(w) + room).rounded(.up))), y0 = max(0, Int(box[1] * Double(h) - room)), y1 = min(h, Int((box[3] * Double(h) + room).rounded(.up)))
                for y in y0..<max(y0, y1) { for x in x0..<max(x0, x1) { free[y * w + x] = false } }
            }
            // The lettering itself, with a soft edge around it.
            let written = StageArtwork.distances(free, size).map { 1 - ScoreNumbers.smoothstep(0, 70 * unit, $0) }
            let inset = max(0.018, artwork["regions"]?["decorativeFrame"]?.number ?? 0), margin = max(4, Int(inset * Double(size.short)))
            for y in 0..<h { for x in 0..<w where y < margin || y >= h - margin || x < margin || x >= w - margin { free[y * w + x] = false } }
            let safe = StageArtwork.distances(free, size).map { ScoreNumbers.smoothstep(0, 54 * unit, $0) }
            let isTrusted = (artwork["confidence"]?.number ?? 0) >= 0.72 && artwork["protection"]?["searched"] == .bool(true)
            // One or two clear subjects. More, or one that fills the picture, stay still.
            let (labels, counts) = StageArtwork.components(subject.map { $0 > 0.74 }, size)
            let found = counts.indices.filter { Double(counts[$0]) > 0.035 * Double(n) }.sorted { counts[$0] > counts[$1] }
            var weights: [[Double]] = [], pivots: [(x: Double, y: Double)] = []
            if isTrusted, (1...2).contains(found.count), found.allSatisfy({ Double(counts[$0]) < 0.6 * Double(n) }) {
                var rows: [(centre: Double, weight: [Double], pivot: (x: Double, y: Double))] = []
                for id in found {
                    let mask = labels.map { $0 == id }, depth = StageArtwork.distances(mask, size)
                    var ys: [Double] = [], all: [(Double, Double)] = []
                    for i in mask.indices where mask[i] { ys.append(Double(i / w)); all.append((Double(i % w), Double(i / w))) }
                    ys.sort()
                    let waist = percentile(sorted: ys, 53), xs = all.filter { $0.1 > waist }.map(\.0)
                    rows.append((mean(all.map(\.0)), zip(depth, safe).map { ScoreNumbers.smoothstep(28 * unit, 202 * unit, $0) * $1 }, (median(xs) / Double(w), percentile(sorted: ys, 81) / Double(h))))
                }
                rows.sort { $0.centre < $1.centre }
                (weights, pivots) = (rows.map(\.weight), rows.map(\.pivot))
            }
            while weights.count < 2 { weights.append([Double](repeating: 0, count: n)) }
            let soft = ScoreRegions.blurred(safe, w, h, sigma: 0.046 * Double(h)), broad = ScoreRegions.blurred(subject.map(Double.init), w, h, sigma: 19 * unit * 2)
            let near = Planes.blur(Planes.blur(kept, max(1, w / 160), size), max(1, w / 160), size)
            try DirectorImages.png(w, h, Planes.interleaved(n) { i, c in c == 3 ? 255 : Planes.step(written[i]) }).write(to: URL(fileURLWithPath: files.letters), options: .atomic)
            try DirectorImages.png(w, h, Planes.interleaved(n) { i, c in c == 0 ? Planes.step(weights[0][i]) : c == 1 ? Planes.step(weights[1][i]) : c == 2 ? Planes.step(soft[i]) : 255 }).write(to: URL(fileURLWithPath: files.regions), options: .atomic)
            try DirectorImages.png(w, h, Planes.interleaved(n) { i, c in
                c == 0 ? Planes.step(Double(subject[i])) : c == 1 ? Planes.step(min(1, max(Double(kept[i]), Double(near[i]) * 2))) : c == 2 ? Planes.step(broad[i]) : 255
            }).write(to: URL(fileURLWithPath: files.matte), options: .atomic)
            return pivots
        }

        // MARK: Light

        /// Places that look like they give light: bright and coloured, or white in a coloured glow, with something darker around.
        private func lamps(_ picture: [SIMD3<Float>], _ light: [Float], _ size: Size, _ subject: [Float], _ boxes: [[Double]], _ bright: Double) -> [PyValue] {
            // In a bright picture nothing painted can be told from a lamp.
            guard bright < 0.58 else { return [] }
            let w = size.width, h = size.height, n = size.count
            let colour = Planes.make(n) { max(picture[$0].x, picture[$0].y, picture[$0].z) - min(picture[$0].x, picture[$0].y, picture[$0].z) }
            let glow = Planes.blur(colour, max(1, w / 90), size), around = Planes.blur(light, max(2, w / 10), size)
            var give = Planes.make(n) { i -> Float in
                let top = max(picture[i].x, picture[i].y, picture[i].z)
                func over(_ a: Float, _ b: Float, _ v: Float) -> Float { let t = min(1, max(0, (v - a) / (b - a))); return t * t * (3 - 2 * t) }
                // Fur and faces catch light, they do not give it.
                return (1 - 0.92 * subject[i]) * over(0.78, 0.97, top) * over(0.16, 0.42, max(colour[i], glow[i])) * over(0.10, 0.34, light[i] - around[i] * 0.72) * over(0.02, 0.22, picture[i].x - picture[i].z + 0.05)
            }
            for box in boxes {
                for y in max(0, Int((box[1] - 0.012) * Double(h)))..<max(max(0, Int((box[1] - 0.012) * Double(h))), min(h, Int((box[3] + 0.012) * Double(h)))) {
                    for x in max(0, Int((box[0] - 0.008) * Double(w)))..<max(max(0, Int((box[0] - 0.008) * Double(w))), min(w, Int((box[2] + 0.008) * Double(w)))) { give[y * w + x] = 0 }
                }
            }
            // Not at its edges, and never in the soft surround of a picture that does not fill the frame.
            let inner = inside, ex = 0.03 * (inner.right - inner.left), ey = 0.05 * (inner.bottom - inner.top)
            let left = Int((inner.left + ex) * Double(w)), right = Int((inner.right - ex) * Double(w)), top = Int((inner.top + ey) * Double(h)), bottom = Int((inner.bottom - ey) * Double(h))
            for i in give.indices where i % w < left || i % w >= right || i / w < top || i / w >= bottom { give[i] = 0 }
            var score = Planes.blur(Planes.blur(give, max(1, w / 48), size), max(1, w / 48), size), found: [PyValue] = [], first: Float = 0
            for _ in 0..<3 where found.count < 2 {
                guard let best = score.indices.max(by: { score[$0] < score[$1] }), score[best] > 0.055, score[best] > first * 0.42 else { break }
                first = max(first, score[best])
                // Its middle, size and colour come from what shines near it.
                let bx = best % w, by = best / w, reach = Int(0.10 * Double(w))
                var total: Float = 0, sx: Float = 0, sy: Float = 0, xx: Float = 0, yy: Float = 0, sum = SIMD3<Float>.zero, tone: Float = 0
                for y in max(0, by - reach)..<min(h, by + reach) { for x in max(0, bx - reach)..<min(w, bx + reach) {
                    let i = y * w + x, g = give[i], fx = Float(x), fy = Float(y)
                    total += g; sx += g * fx; sy += g * fy; xx += g * fx * fx; yy += g * fy * fy
                    let c = g * colour[i]; sum += c * picture[i]; tone += c
                } }
                guard total > 0, tone > 0 else { break }
                let mx = sx / total, my = sy / total, spreadX = Double(max(0, xx / total - mx * mx).squareRoot()) / Double(w), spreadY = Double(max(0, yy / total - my * my).squareRoot()) / Double(h)
                let rgb = [sum.x, sum.y, sum.z].map { Double($0 / tone) }
                // How much of its place really shines. Highlights scattered over people or snow fill little of theirs.
                let filled = Double(total) / max(1, 4 * Double.pi * spreadX * Double(w) * spreadY * Double(h))
                if filled >= 0.23 {
                    found.append(.dict(PyDict([("x", .float(pyRound(Double(mx) / Double(w), 4))), ("y", .float(pyRound(Double(my) / Double(h), 4))), ("width", .float(pyRound(spreadX, 4))), ("height", .float(pyRound(spreadY, 4))),
                                               ("colour", .list(rgb.map { .float(pyRound($0, 3)) })), ("strength", .float(pyRound(min(1, Double(score[best]) / 0.30), 3))), ("filled", .float(pyRound(filled, 3)))])))
                }
                for i in score.indices {
                    let dx = Double(i % w - bx) / Double(w), dy = Double(i / w - by) / Double(h)
                    if dx * dx / (0.17 * 0.17) + dy * dy / (0.28 * 0.28) < 1 { score[i] = 0 }
                }
            }
            return found
        }

        /// Where in the frame the picture itself is.
        private var inside: (left: Double, top: Double, right: Double, bottom: Double) { (max(0, frame[0]), max(0, frame[1]), min(1, frame[0] + frame[2]), min(1, frame[1] + frame[3])) }

        /// Two places in the upper half that are dark, open and blue: no subject, no lettering, and no wall of a room.
        private func sky(_ picture: [SIMD3<Float>], _ light: [Float], _ size: Size, _ subject: [Float], _ boxes: [[Double]], _ bright: Double) -> PyValue {
            guard bright < 0.5 else { return .none }
            let inner = inside, tall = inner.bottom - inner.top, w = size.width, h = size.height, rough = Planes.blur(Planes.make(size.count) { i -> Float in
                let x = i % w, right = x + 1 < w ? light[i + 1] : light[i], below = i + w < light.count ? light[i + w] : light[i]
                return abs(right - light[i]) + abs(below - light[i])
            }, max(1, w / 120), size)
            func cost(_ x: Double, _ y: Double) -> Double {
                var dark = 0.0, busy = 0.0, taken = 0.0, cold = 0.0, count = 0.0
                for j in stride(from: max(0, Int((y - 0.13 * tall) * Double(h))), to: min(h, Int((y + 0.07 * tall) * Double(h))), by: 2) {
                    for i in stride(from: max(0, Int((x - 0.07) * Double(w))), to: min(w, Int((x + 0.07) * Double(w))), by: 2) {
                        let at = j * w + i
                        dark += Double(light[at]); busy += Double(rough[at]); taken += Double(subject[at]); cold += Double(picture[at].z - picture[at].x); count += 1
                    }
                }
                // Indoors it is dark as well, but not blue.
                guard count > 0, cold / count > 0.09, dark / count < 0.34 else { return 9 }
                let isWritten = boxes.contains { $0[0] < x + 0.05 && $0[2] > x - 0.05 && $0[1] < y + 0.02 * tall && $0[3] > y - 0.10 * tall }
                return dark / count * 1.2 + busy / count + taken / count * 0.5 - cold / count + (isWritten ? 1 : 0)
            }
            let from = inner.left + 0.10, to = inner.right - 0.08
            var best = (cost: 9.0, left: 0.0, right: 0.0, y: 0.0)
            for part in stride(from: 0.24, through: 0.36, by: 0.02) {
                let y = inner.top + part * tall
                let places = stride(from: from, through: to, by: 0.02).map { (x: $0, cost: cost($0, y)) }
                for (i, a) in places.enumerated() where a.cost < best.cost {
                    // Far enough apart to answer each other.
                    for b in places[(i + 1)...] where b.x - a.x >= 0.24 && max(a.cost, b.cost) + 0.2 * min(a.cost, b.cost) < best.cost { best = (max(a.cost, b.cost) + 0.2 * min(a.cost, b.cost), a.x, b.x, y) }
                }
            }
            return best.cost < 0.36 ? [.float(pyRound(best.left, 3)), .float(pyRound(best.right, 3)), .float(pyRound(best.y, 3))] : .none
        }
    }
}

enum ScoreRegions {
    /// A Gaussian blur in both directions, with mirrored ends.
    static func blurred(_ values: [Double], _ w: Int, _ h: Int, sigma: Double) -> [Double] {
        let rows = Slots<[Double]>(h), columns = Slots<[Double]>(w)
        DispatchQueue.concurrentPerform(iterations: h) { y in rows[y] = ScoreNumbers.blur(Array(values[y * w..<(y + 1) * w]), sigma) }
        let across = rows.values.map { $0! }
        DispatchQueue.concurrentPerform(iterations: w) { x in columns[x] = ScoreNumbers.blur((0..<h).map { across[$0][x] }, sigma) }
        let down = columns.values.map { $0! }
        return (0..<w * h).map { down[$0 % w][$0 / w] }
    }
}
