import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// `artwork.analyse`: what the director needs to know about a picture. Its
/// subject cut out, the background filled in behind it, a glow around its
/// outline in six parts, its text and faces kept still, its colours and light.
///
/// The picture itself is never changed. Everything made from it is kept under
/// the picture's bytes, with keys of its own, so files Python made stay as
/// they are for the songs that use them.
struct ArtworkAnalysis {
    static let version = 6, sectors = 6
    private static let longest = 2048, longestPlate = 4096

    let path: String, folder: String, ffmpeg: String

    /// - identity: the picture's checksum and that of its protection mask.
    /// - cache: the `artwork` folder.
    /// - finder: `protokealign`, which asks Apple's Vision for subject, faces and text. Without it, contrast decides.
    static func analyse(_ path: String, identity: PyValue, cache: String, ffmpeg: String, finder: String?) throws -> PyValue {
        let tool: PyValue = try finder.map { .str(try FileIdentity.sha256(of: URL(fileURLWithPath: $0))) } ?? .none
        let folder = "\(cache)/\(MusicEvidence.key(["native", .int(version), identity, tool]).prefix(24))", report = folder + "/analysis.json", own = PythonPath.resolved(path)
        if var known = FileManager.default.contents(atPath: report).flatMap({ try? PyValue.parse($0) })?.dictValue, var protection = known["protection"]?.dictValue {
            // The same picture may have moved since.
            if protection.flag("originalAsset") { protection["plate"] = .str(own); known["protection"] = .dict(protection) }
            let made = ["plate", "overlay", "safeMotion"].compactMap { protection[$0]?.ifTruthy?.string } + ["subject", "background"].compactMap { known[$0]?.ifTruthy?.string } + (known["rim"]?.listValue ?? []).compactMap(\.string)
            if made.allSatisfy(TrackDiscovery.isFile), finder == nil || protection.flag("searched") { return .dict(known) }
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let result = try ArtworkAnalysis(path: path, folder: folder, ffmpeg: ffmpeg).run(identity, finder, own)
        try writeAtomically(result.dumped(), toPath: report)
        return result
    }

    // MARK: Reading and writing

    /// The picture at a size: four planes, or one when only its grey matters.
    private func pixels(_ path: String, _ size: Size, grey: Bool = false, scaling: String = "area") throws -> [UInt8] {
        let target = folder + "/.decoded-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: target) }
        do {
            try HelperProcess(URL(fileURLWithPath: ffmpeg), ["-v", "error", "-i", path, "-frames:v", "1", "-vf", "scale=\(size.width):\(size.height):flags=\(scaling)",
                                                             "-f", "rawvideo", "-pix_fmt", grey ? "gray" : "rgba", "-y", "file:" + target], timeout: 20).runAndWait()
        } catch { throw PreparedState.Unsupported("The artwork cannot be read.") }
        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: target)))
        guard bytes.count == size.count * (grey ? 1 : 4) else { throw PreparedState.Unsupported("The artwork cannot be read.") }
        return bytes
    }

    private func write(_ name: String, _ size: Size, _ pixels: [UInt8]) throws -> String {
        let target = "\(folder)/\(name)"
        try DirectorImages.png(size.width, size.height, pixels).write(to: URL(fileURLWithPath: target), options: .atomic)
        return target
    }

    struct Size {
        let width, height: Int
        var count: Int { width * height }
        var short: Int { min(width, height) }
    }

    // MARK: The analysis

    private func run(_ identity: PyValue, _ finder: String?, _ own: String) throws -> PyValue {
        guard let (width, height) = PictureSize.read(path), width > 0, height > 0 else { throw PreparedState.Unsupported("The picture is damaged.") }
        let scale = min(1, Double(Self.longest) / Double(max(width, height)))
        let size = Size(width: max(2, Int(Double(width) * scale) / 2 * 2), height: max(2, Int(Double(height) * scale) / 2 * 2)), w = size.width, h = size.height
        let bytes = try pixels(path, size), colours = (0..<3).map { c in Planes.make(size.count) { Float(bytes[$0 * 4 + c]) / 255 } }

        // The subject.
        var mask: [Float]?, confidence = 0.0, method = "none", faces: [PyValue] = [], salient: [PyValue] = [], text: [PyValue] = []
        var isSearched = false
        if let finder {
            let place = folder + "/.found-\(UUID().uuidString)"
            try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: place) }
            // What it reported before failing still counts. The first search after an installation can take half a minute.
            _ = try? HelperProcess(URL(fileURLWithPath: finder), ["artwork-mask", "--image", path, "--mask", place + "/mask.png", "--report", place + "/report.json"], timeout: 150).runAndWait()
            if let data = FileManager.default.contents(atPath: place + "/report.json") {
                let found = try PyValue.parse(data)
                (faces, salient, text) = (found["faces"]?.listValue ?? [], found["salient"]?.listValue ?? [], found["textPolygons"]?.listValue ?? [])
                isSearched = found["textPolygons"] != nil
                if TrackDiscovery.isFile(place + "/mask.png"), found["instances"]?.number ?? 0 > 0 {
                    let grey = try pixels(place + "/mask.png", size, grey: true)
                    mask = grey.map { Float($0) / 255 }
                    (method, confidence) = (found["method"]?.string ?? "Vision", 0.85)
                }
            }
        }
        if mask == nil {
            (mask, confidence) = Self.contrast(colours, size)
            method = mask == nil ? "none" : "colour-contrast heuristic"
        }
        // Faces that were found stay out of the background that moves.
        if mask != nil {
            for face in faces.compactMap({ $0.listValue?.compactMap(\.number) }) where face.count >= 4 {
                let x = Int(face[0] * Double(w)), y = Int(face[1] * Double(h)), right = min(w, x + Int(face[2] * Double(w))), bottom = min(h, y + Int(face[3] * Double(h)))
                for row in max(0, y)..<max(max(0, y), bottom) { for column in max(0, x)..<max(max(0, x), right) { mask![row * w + column] = 1 } }
            }
        }
        let cover = mask.map { $0.reduce(0) { $0 + Double($1) } / Double(size.count) } ?? 0
        var result = PyDict([("version", .int(Self.version)), ("width", .int(w)), ("height", .int(h)), ("source", .dict(PyDict([("width", .int(width)), ("height", .int(height))]))),
                             ("method", .str(method)), ("confidence", .float(confidence)), ("coverage", .float(pyRound(cover, 3))), ("faces", .list(faces)), ("salient", .list(salient)),
                             ("palette", Self.palette(colours, size))])

        // Light and rest.
        let light = Planes.make(size.count) { Self.luminance(Double(colours[0][$0]), Double(colours[1][$0]), Double(colours[2][$0])) }
        let total = max(1e-8, pairwiseSum(light))
        let across = pairwiseSum(Planes.make(size.count) { (i: Int) -> Double in
            let place: Double = Double(i % w) / Double(w)
            return light[i] * (place - 0.5)
        })
        let down = pairwiseSum(Planes.make(size.count) { (i: Int) -> Double in
            let place: Double = Double(i / w) / Double(h)
            return light[i] * (place - 0.5)
        })
        result["light"] = [.float(pyRound(across / total, 3)), .float(pyRound(down / total, 3))]
        let rough = Planes.blur(Self.detail(light, size), 8, size), near = mask.map { Planes.blur($0, 16, size) }
        let busy = near.map { near in Planes.make(size.count) { rough[$0] + Double(near[$0]) } } ?? rough
        let thirds: [(Double, Double)] = [(0, 1.0 / 3), (1.0 / 3, 2.0 / 3), (2.0 / 3, 1)]
        let bands = thirds.map { (top: Double, bottom: Double) in mean(busy[Int(Double(h) * top) * w..<Int(Double(h) * bottom) * w]) }
        result["quietBand"] = .str(["upper", "center", "lower"][bands.indices.reduce(0) { bands[$1] < bands[$0] ? $1 : $0 }])

        let isReliable = method == "Vision foreground instance mask" && cover >= 0.03 && cover <= 0.75
        var protection = try protect(Size(width: width, height: height), text, isReliable ? mask : nil, size, faces, isReliable, own)
        result["protection"] = PyValue.none
        result["quietBands"] = .list(bands.map { .float(pyRound($0, 5)) })
        result["textDetector"] = text.isEmpty ? "fallback protection bands" : "Vision line and character geometry"
        protection["originalAsset"] = .bool(protection["plate"]?.string == own)
        // No lettering found is only an answer when somebody looked.
        protection["searched"] = .bool(isSearched)
        result["protection"] = .dict(protection)
        result["assetIdentity"] = identity
        result["regions"] = .dict(PyDict([("faces", .list(faces)), ("supportingObjects", .list(salient)), ("brandingAndTypography", .list(text)),
                                          ("decorativeFrame", protection["edgeInset"]!), ("foreground", .bool(mask != nil))]))

        // Bright, colourful details beside the middle, for light accents.
        var score = Planes.blur(Planes.make(size.count) { i -> Double in
            let (r, g, b) = (colours[0][i], colours[1][i], colours[2][i])
            return light[i] * Double(max(r, g, b) - min(r, g, b))
        }, max(1, w / 65), size)
        if let mask { for i in score.indices { score[i] *= Double(1 - min(max(mask[i], 0), 1)) } }
        var points: [PyValue] = []
        for (left, right) in [(0.09, 0.39), (0.61, 0.91)] {
            let x0 = Int(Double(w) * left), x1 = max(x0 + 1, Int(Double(w) * right)), y0 = Int(Double(h) * 0.24), y1 = max(y0 + 1, Int(Double(h) * 0.72))
            var best = y0 * w + x0
            for y in y0..<y1 { for x in x0..<x1 where score[y * w + x] > score[best] { best = y * w + x } }
            guard score[best] >= 0.035 else { continue }
            points.append(.dict(PyDict([("x", .float(pyRound(Double(best % w) / Double(w), 4))), ("y", .float(pyRound(Double(best / w) / Double(h), 4))),
                                        ("rgb", .list(colours.map { .float(pyRound(Double($0[best]), 3)) }))])))
        }
        result["lightPoints"] = .list(points)
        guard let mask, cover >= 0.03, cover <= 0.85, mask.contains(where: { $0 > 0.5 }) else {
            result["subject"] = PyValue.none
            return .dict(result)
        }
        try cut(mask, bytes, colours, size, &result)
        return .dict(result)
    }

    /// The layers around the subject.
    private func cut(_ mask: [Float], _ bytes: [UInt8], _ colours: [[Float]], _ size: Size, _ result: inout PyDict) throws {
        let w = size.width, n = size.count
        let soft = Planes.blur(mask, max(1, w / 700), size).map { min(max($0, 0), 1) }, solid = Planes.make(n) { mask[$0] > 0.5 ? 1.0 : 0 }
        func spread(_ by: Int, _ over: Double, _ feather: Int) -> [Double] {
            let near = Planes.blur(solid, by, size)
            return Planes.blur(Planes.make(n) { near[$0] > over ? 1.0 : 0 }, feather, size).map { min(max($0, 0), 1) }
        }
        // The cut-out keeps a margin of the picture, so a fingertip the mask just misses travels with the subject.
        let margin = max(2, w / 45), carried = spread(margin, 0.04, margin / 3)
        let subject = try write("subject.png", size, Planes.interleaved(n) { i, c in c < 3 ? bytes[i * 4 + c] : Planes.step(carried[i]) })
        // The background is filled in further out than that, so nothing of the subject shows when the two part.
        let grown = spread(max(3, w / 28), 0.03, max(2, w / 160)), kept = grown.map { 1 - $0 }
        var filled = colours.map { $0.map(Double.init) }
        for radius in [w / 12, w / 40, w / 120] {
            let share = Planes.blur(kept, max(2, radius), size)
            for c in 0..<3 {
                let around = Planes.blur(Planes.make(n) { Double(colours[c][$0]) * kept[$0] }, max(2, radius), size), before = filled[c]
                filled[c] = Planes.make(n) { share[$0] > 0.02 ? around[$0] / max(share[$0], 1e-4) : before[$0] }
            }
        }
        let background = try write("background.png", size, Planes.interleaved(n) { i, c in
            c < 3 ? Planes.step(Double(colours[c][i]) * kept[i] + filled[c][i] * grown[i]) : 255
        })
        // A soft glow just outside the outline, in six parts so that light can travel around it.
        let wide = Planes.blur(mask, max(2, w / 110), size), narrow = Planes.blur(mask, max(1, w / 400), size)
        let halo = Planes.make(n) { i -> Float in
            let outside = min(max((wide[i] - soft[i]) * 2.5, 0), 1) * (1 - soft[i]), inside = min(max(soft[i] * (1 - narrow[i]) * 3, 0), 1)
            return min(max(outside + 0.6 * inside, 0), 1)
        }
        var across = 0, down = 0, count = 0, bits = [UInt8](repeating: 0, count: (n + 7) / 8)
        for i in mask.indices where mask[i] > 0.5 { across += i % w; down += i / w; count += 1; bits[i / 8] |= 0x80 >> UInt8(i % 8) }
        let cx = Double(across) / Double(count), cy = Double(down) / Double(count)
        let angles = Planes.make(n) { atan2(Double($0 / w) - cy, Double($0 % w) - cx) }
        var rims: [PyValue] = []
        for sector in 0..<Self.sectors {
            let centre = -Double.pi + (Double(sector) + 0.5) * 2 * .pi / Double(Self.sectors)
            rims.append(.str(try write("rim-\(sector).png", size, Planes.interleaved(n) { i, c in
                if c < 3 { return 255 }
                if halo[i] == 0 { return 0 }
                let turn = angles[i] - centre, near = min(max(cos(atan2(sin(turn), cos(turn)) * Double(Self.sectors) / 2), 0), 1)
                return Planes.step(min(max(Double(halo[i]) * (near * near), 0), 1))
            })))
        }
        result["subject"] = .str(subject)
        result["background"] = .str(background)
        result["rim"] = .list(rims)
        result["subjectSHA256"] = .str(FileIdentity.sha256(of: Data(bits)))
        result["centre"] = [.float(pyRound(cx / Double(w), 3)), .float(pyRound(cy / Double(size.height), 3))]
    }

    // MARK: Protection

    /// What stays where it is over every effect: text, faces, the subject and the edge.
    private func protect(_ original: Size, _ polygons: [PyValue], _ foreground: [Float]?, _ analysed: Size, _ faces: [PyValue], _ isReliable: Bool, _ own: String) throws -> PyDict {
        let scale = min(1, Double(Self.longestPlate) / Double(max(original.width, original.height)))
        let size = Size(width: max(1, pyRoundInt(Double(original.width) * scale)), height: max(1, pyRoundInt(Double(original.height) * scale))), w = size.width, h = size.height, n = size.count
        let source = try pixels(path, size, scaling: "lanczos")
        var influence = [Bool](repeating: false, count: n)
        for polygon in polygons { Self.fill(&influence, size, (polygon.listValue ?? []).compactMap { $0.listValue?.compactMap(\.number) }.filter { $0.count >= 2 }.map { ($0[0], $0[1]) }) }
        for box in faces.compactMap({ $0.listValue?.compactMap(\.number) }) where box.count >= 4 {
            let (x, y, bw, bh) = (box[0], box[1], box[2], box[3])
            Self.fill(&influence, size, [(x, y), (x + bw, y), (x + bw, y + bh), (x, y + bh)])
        }
        if let foreground {
            let columns = (0..<w).map { min(Int(Double($0 * analysed.width) / Double(w)), analysed.width - 1) }
            for y in 0..<h {
                let row = min(Int(Double(y * analysed.height) / Double(h)), analysed.height - 1) * analysed.width
                for x in 0..<w where foreground[row + columns[x]] >= 0.45 { influence[y * w + x] = true }
            }
        }
        func share(_ part: Double) -> Int { pyRoundInt(Double(size.short) * part) }
        // Room for shadows, outlines and what scaling reads around a pixel.
        let near = Planes.blur(influence.map { $0 ? Float(1) : 0 }, max(2, share(0.010)), size)
        var kept = near.map { $0 > 0.0001 }
        let edge = max(1, share(0.035)), top = pyRoundInt(Double(h) * (polygons.isEmpty ? 0.27 : 0.23)), bottom = pyRoundInt(Double(h) * (polygons.isEmpty ? 0.86 : 0.90))
        for y in 0..<h {
            let isBand = y < edge || y >= h - edge || y < top || y >= bottom
            for x in 0..<w where isBand || x < edge || x >= w - edge { kept[y * w + x] = true }
        }
        let manual = PythonPath.replacingSuffix(path, with: ".protect.png"), isManual = TrackDiscovery.isFile(manual)
        if isManual {
            guard let (mw, mh) = PictureSize.read(manual), (mw, mh) == (original.width, original.height) else { throw PreparedState.Unsupported("The artwork protection mask must match the artwork’s pixel dimensions.") }
            let grey = try pixels(manual, size, grey: true)
            for i in kept.indices where Float(grey[i]) / 255 >= 0.5 { kept[i] = true }
        }
        let still = kept, feathered = Planes.blur(kept.map { $0 ? Float(1) : 0 }, max(1, share(0.003)), size)
        // One stationary base, with transparency flattened the same way below and above the effects.
        let isFlat = scale == 1 && !(0..<n).contains { source[$0 * 4 + 3] < 255 }
        let colours = (0..<3).map { c in Planes.make(n) { i -> Float in
            let value = Float(source[i * 4 + c]) / 255
            return isFlat ? value : value * (Float(source[i * 4 + 3]) / 255)
        } }
        let bytes = isFlat ? source : Planes.interleaved(n) { i, c in c < 3 ? Planes.step(colours[c][i]) : 255 }
        let plate = isFlat ? own : try write("original.png", size, bytes)
        func over(_ name: String, _ alpha: (Int) -> Float) throws -> String {
            try withoutActuallyEscaping(alpha) { alpha in try write(name, size, Planes.interleaved(n) { i, c in c < 3 ? bytes[i * 4 + c] : Planes.step(alpha(i)) }) }
        }
        let overlay = try over("protected.png") { still[$0] ? max(feathered[$0], 1) : feathered[$0] }
        var motion: String?
        if isReliable, !polygons.isEmpty || isManual {
            // A guard wider than the layer may travel, and no place with fine detail: lettering the search missed stays out too.
            let margin = max(3, share(0.019))
            let light = Planes.make(n) { Self.luminance(colours[0][$0], colours[1][$0], colours[2][$0]) }
            let rough = Planes.blur(Self.detail(light, size), max(2, share(0.004)), size)
            let banned = Planes.blur(Planes.make(n) { still[$0] || rough[$0] > 0.035 ? Float(1) : 0 }, margin, size), safe = banned.map { !($0 > 0.0001) }
            if Double(safe.count(where: { $0 })) / Double(n) >= 0.045 {
                let alpha = Planes.blur(safe.map { $0 ? Float(1) : 0 }, max(2, margin / 3), size)
                motion = try over("safe-motion.png") { safe[$0] ? alpha[$0] : 0 }
            }
        }
        return PyDict([("schema", "protoke.artwork-protection/1"), ("mode", "stationary-source"), ("origin", "top-left"), ("text", .list(polygons)),
                       ("edgeInset", .float(pyRound(Double(edge) / Double(size.short), 5))), ("fallbackBands", .bool(polygons.isEmpty)), ("manual", .bool(isManual)),
                       ("plate", .str(plate)), ("overlay", .str(overlay)), ("safeMotion", motion.map(PyValue.str) ?? .none),
                       ("coverage", .float(pyRound(Double(kept.count(where: { $0 })) / Double(n), 5)))])
    }

    /// Marks the pixels whose centres are inside a polygon with corners from 0 to 1.
    static func fill(_ mask: inout [Bool], _ size: Size, _ corners: [(Double, Double)]) {
        guard !corners.isEmpty else { return }
        let points = corners.map { (x: min(max($0.0, 0), 1) * Double(size.width), y: min(max($0.1, 0), 1) * Double(size.height)) }
        let x0 = Int(points.map(\.x).min()!), x1 = Int(points.map(\.x).max()!.rounded(.up)), y0 = Int(points.map(\.y).min()!), y1 = Int(points.map(\.y).max()!.rounded(.up))
        for row in y0..<y1 {
            let y = Double(row) + 0.5
            var crossings: [Double] = []
            for (i, a) in points.enumerated() {
                let b = points[(i + 1) % points.count]
                if a.y != b.y, (a.y > y) != (b.y > y) { crossings.append(a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)) }
            }
            for column in x0..<x1 where crossings.count(where: { Double(column) + 0.5 < $0 }) % 2 == 1 { mask[row * size.width + column] = true }
        }
    }

    // MARK: Colour

    private static func luminance<T: BinaryFloatingPoint>(_ r: T, _ g: T, _ b: T) -> T where T: ExpressibleByFloatLiteral { r * 0.2126 + g * 0.7152 + b * 0.0722 }

    /// How much each pixel differs from those to its left and above.
    private static func detail<T: BinaryFloatingPoint & Sendable>(_ light: [T], _ size: Size) -> [T] {
        let w = size.width
        return Planes.make(size.count) { i in abs(light[i] - light[i % w == 0 ? i : i - 1]) + abs(light[i] - light[i < w ? i : i - w]) }
    }

    /// A subject by its contrast with the picture's border, if that finds something compact.
    static func contrast(_ colours: [[Float]], _ size: Size) -> ([Float]?, Double) {
        let w = size.width, h = size.height, n = size.count
        let rows = Array(0..<h / 12) + Array(h - (h + 11) / 12..<h), columns = Array(0..<w / 12) + Array(w - (w + 11) / 12..<w)
        let usual = colours.map { plane -> Float in
            var border = rows.flatMap { plane[$0 * w..<($0 + 1) * w] }
            for y in 0..<h { for x in columns { border.append(plane[y * w + x]) } }
            border.sort()
            let middle = border.count / 2
            return border.count % 2 == 1 ? border[middle] : (border[middle - 1] + border[middle]) / 2
        }
        let weighted = Planes.make(n) { i -> Double in
            let r = colours[0][i] - usual[0], g = colours[1][i] - usual[1], b = colours[2][i] - usual[2]
            let x = (Double(i % w) - Double(w) / 2) / (0.45 * Double(w)), y = (Double(i / w) - Double(h) / 2) / (0.5 * Double(h))
            return Double((r * r + g * g + b * b).squareRoot()) * exp(-(x * x + y * y))
        }
        let smooth = Planes.blur(weighted, max(2, w / 200), size), threshold = percentile(smooth, 70)
        let mask = Planes.blur(smooth.map { $0 > threshold ? Float(1) : 0 }, max(2, w / 150), size).map { $0 > 0.5 }
        var left = w, right = 0, top = h, bottom = 0, count = 0
        for i in mask.indices where mask[i] { left = min(left, i % w); right = max(right, i % w); top = min(top, i / w); bottom = max(bottom, i / w); count += 1 }
        guard (0.06...0.6).contains(Double(count) / Double(n)) else { return (nil, 0) }
        let compact = Double(count) / Double((bottom - top + 1) * (right - left + 1))
        return compact < 0.35 ? (nil, 0) : (mask.map { $0 ? 1 : 0 }, pyRound(0.4 * compact, 2))
    }

    /// Five colours that stand for the picture, the most common first.
    static func palette(_ colours: [[Float]], _ size: Size) -> PyValue {
        var random = NumPyRandom(seed: 3)
        let picked = random.choice(size.count, min(size.count, 20_000)), points = picked.map { i in (colours[0][i], colours[1][i], colours[2][i]) }, count = min(5, points.count)
        var centres = random.choice(points.count, count).map { points[$0] }, nearest = [Int](repeating: 0, count: points.count)
        for _ in 0..<12 {
            var sums = [(Float, Float, Float)](repeating: (0, 0, 0), count: count), sizes = [Int](repeating: 0, count: count)
            for (i, p) in points.enumerated() {
                var best = 0, least = Float.infinity
                for (k, c) in centres.enumerated() {
                    let (r, g, b) = (p.0 - c.0, p.1 - c.1, p.2 - c.2), distance = r * r + g * g + b * b
                    if distance < least { (best, least) = (k, distance) }
                }
                nearest[i] = best
                sums[best] = (sums[best].0 + p.0, sums[best].1 + p.1, sums[best].2 + p.2)
                sizes[best] += 1
            }
            for k in 0..<count where sizes[k] > 0 { let size = Float(sizes[k]); centres[k] = (sums[k].0 / size, sums[k].1 / size, sums[k].2 / size) }
        }
        let weights = (0..<count).map { k in Double(nearest.count(where: { $0 == k })) / Double(nearest.count) }
        return .list((0..<count).map { $0 }.stablySorted { weights[$0] > weights[$1] }.map { k in
            let c = centres[k]
            return .dict(PyDict([("rgb", .list([c.0, c.1, c.2].map { .float(pyRound(Double($0), 3)) })), ("weight", .float(pyRound(weights[k], 3)))]))
        })
    }
}

/// Whole pictures worked through on every core. Precision follows NumPy's.
enum Planes {
    private struct Shared<T>: @unchecked Sendable { let base: UnsafeMutablePointer<T> }
    private struct Work<T>: @unchecked Sendable { let value: (Int) -> T }

    /// One value for each pixel.
    static func make<T>(_ count: Int, _ value: @escaping (Int) -> T) -> [T] {
        let work = Work(value: value), block = 1 << 16
        return [T](unsafeUninitializedCapacity: count) { buffer, filled in
            if count > 0 {
                let out = Shared(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: (count + block - 1) / block) { part in
                    for i in part * block..<min(count, (part + 1) * block) { (out.base + i).initialize(to: work.value(i)) }
                }
            }
            filled = count
        }
    }

    static func interleaved(_ count: Int, _ value: @escaping (Int, Int) -> UInt8) -> [UInt8] { make(count * 4) { value($0 / 4, $0 % 4) } }

    /// A channel from 0 to 1 as a byte.
    static func step(_ value: Double) -> UInt8 { UInt8(min(max(value * 255 + 0.5, 0), 255)) }
    static func step(_ value: Float) -> UInt8 { UInt8(min(max(value * 255 + 0.5, 0), 255)) }

    /// `artwork.blur`: the mean of a square around each pixel, twice, with the edge continued.
    /// Sums run along whole lines as NumPy's do, so rounding is the same.
    static func blur<T: BinaryFloatingPoint & SendableMetatype & Sendable>(_ values: [T], _ radius: Int, _ size: ArtworkAnalysis.Size) -> [T] {
        let r = max(1, radius), w = size.width, h = size.height, width = T(2 * r + 1)
        var values = values, next = values
        values.withUnsafeMutableBufferPointer { first in
            next.withUnsafeMutableBufferPointer { second in
                var from = Shared(base: first.baseAddress!), to = Shared(base: second.baseAddress!)
                for _ in 0..<2 {
                    let strip = 32
                    DispatchQueue.concurrentPerform(iterations: (w + strip - 1) / strip) { [from, to] part in
                        let x0 = part * strip, columns = min(w, x0 + strip) - x0, rows = h + 2 * r + 1
                        withUnsafeTemporaryAllocation(of: T.self, capacity: rows * columns) { sums in
                            for row in 0..<rows {
                                let line = from.base + min(max(row - r - 1, 0), h - 1) * w + x0
                                for x in 0..<columns { sums[row * columns + x] = row == 0 ? line[x] : sums[(row - 1) * columns + x] + line[x] }
                            }
                            for y in 0..<h { for x in 0..<columns { to.base[y * w + x0 + x] = (sums[(y + 2 * r + 1) * columns + x] - sums[y * columns + x]) / width } }
                        }
                    }
                    swap(&from, &to)
                    DispatchQueue.concurrentPerform(iterations: (h + 15) / 16) { [from, to] part in
                        withUnsafeTemporaryAllocation(of: T.self, capacity: w + 2 * r + 1) { sums in
                            for y in part * 16..<min(h, (part + 1) * 16) {
                                let line = from.base + y * w, out = to.base + y * w
                                var sum = T(0)
                                for i in 0..<w + 2 * r + 1 { sum += line[min(max(i - r - 1, 0), w - 1)]; sums[i] = sum }
                                for x in 0..<w { out[x] = (sums[x + 2 * r + 1] - sums[x]) / width }
                            }
                        }
                    }
                    swap(&from, &to)
                }
            }
        }
        return values
    }
}
