import Foundation
import ProtokeDirector
import ProtokeNumerics

/// Manual automation routes compiled to curves (`visual_automation.py`).
enum Automation {
    static let presets = ["off", "minimal", "cinematic", "electronic", "industrial", "winter", "vocalist", "instrumental", "reduced-motion"]
    static let destinations: [String: Set<String>] = [
        "image": ["x", "y", "scale", "rotation", "glow", "distortion", "blur", "exposure", "contrast", "saturation", "hue", "vignette", "light"],
        "particles": ["emission", "opacity", "y", "x", "fall"], "visor": ["x", "y", "scale", "rotation", "opacity", "glow"],
        "text": ["x", "y", "scale", "opacity", "glow"], "waveform": ["opacity", "glow"],
    ]
    private static let scalars: [(String, PyValue, PyValue, PyValue)] = [
        ("amount", 1, -8, 8), ("inputMin", 0, -30000, 30000), ("inputMax", 1, -30000, 30000), ("outputMin", 0, -8, 8), ("outputMax", 1, -8, 8),
        ("offset", 0, -12, 12), ("attack", 0.04, 0, 6), ("release", 0.22, 0, 12), ("hold", 0.01, 0, 5), ("smoothing", 0, 0, 8), ("threshold", 0, 0, 0.999),
        ("deadZone", 0, 0, 0.999), ("hysteresis", 0, 0, 1), ("slew", 0, 0, 100), ("gain", 1, 0, 8), ("bias", 0, -1, 1), ("priority", 0, -100, 100),
        ("minConfidence", 0, 0, 1),
    ]

    static func sanitise(_ value: PyValue) -> PyDict? {
        guard let row = value.dictValue, let target = row["layer"]?.string, let parameter = row["parameter"]?.string,
              destinations[target]?.contains(parameter) == true else { return nil }
        var result = PyDict([("layer", .str(target)), ("parameter", .str(parameter))])
        for (name, standard, low, high) in scalars { result[name] = Look.bounded(row[name], standard, low, high) }
        for name in ["source", "feature", "gateSource", "gateFeature"] {
            result[name] = .str(String(String.UnicodeScalarView((row[name]?.string ?? "").unicodeScalars.prefix(64))))
        }
        guard result["source"]!.truthy, result["feature"]!.truthy, result.number("inputMin", 0) < result.number("inputMax", 0) else { return nil }
        func choice(_ key: String, _ options: [String]) { result[key] = .str(row[key]?.string.flatMap { options.contains($0) ? $0 : nil } ?? options[0]) }
        choice("combine", ["add", "multiply", "max", "min", "replace"])
        choice("response", ["linear", "soft", "exponential", "logarithmic", "compressed", "custom"])
        for field in ["invert", "gateInvert", "signed"] { result[field] = .bool(row[field] == .bool(true)) }
        result["enabled"] = .bool(row["enabled"] != .bool(false))
        if let points = row["curve"]?.listValue {
            result["curve"] = .list(points.prefix(24).compactMap { point in
                guard let pair = point.listValue, pair.count == 2 else { return nil }
                return .list([Look.bounded(pair[0], 0, 0, 1), Look.bounded(pair[1], 0, 0, 1)])
            })
        }
        return result
    }

    static func routes(_ preset: String) -> [PyValue] {
        func route(_ source: String, _ feature: String, _ layer: String, _ parameter: String, _ amount: Double, _ more: (String, PyValue)...) -> PyDict {
            PyDict([("source", .str(source)), ("feature", .str(feature)), ("layer", .str(layer)), ("parameter", .str(parameter)), ("amount", .float(amount))] + more)
        }
        let bass = route("bass", "intensity", "image", "distortion", 0.48, ("attack", 0.18), ("release", 0.5))
        let drum = route("drums", "event:transient", "image", "scale", 0.045, ("attack", 0.025), ("release", 0.17), ("response", "soft"),
                         ("gateSource", "vocals"), ("gateFeature", "activity"), ("gateInvert", true))
        let sparkle = route("percussion", "event:high-impact", "particles", "emission", 0.58, ("attack", 0.02), ("release", 0.4))
        let warm = route("instrument", "centroid", "image", "hue", 0.26, ("inputMin", 180), ("inputMax", 3800), ("attack", 0.7), ("release", 1.5))
        let lyric = route("vocals", "intensity", "text", "glow", 0.55, ("attack", 0.28), ("release", 0.43))
        let eye = route("vocals", "activity", "visor", "glow", 0.85, ("attack", 0.10))
        let anticipation = route("bass", "event:bass-impact", "image", "scale", 0.043, ("offset", -0.36), ("attack", 0.18), ("release", 0.5))
        let rows: [PyDict] = switch preset {
        case "minimal": [route("master", "intensity", "image", "exposure", 0.04, ("attack", 0.40)), lyric]
        case "cinematic": [anticipation, warm, lyric, route("master", "activity", "particles", "opacity", 0.12),
                           route("vocals", "event:vocal-entrance", "image", "light", 0.27, ("offset", -0.22), ("attack", 0.18))]
        case "electronic": [drum, bass, sparkle, warm, eye, lyric,
                            route("drums", "event:transient", "image", "rotation", 0.034, ("signed", true), ("release", 0.16)),
                            route("master", "density", "particles", "opacity", 0.22, ("inputMax", 7))]
        case "industrial": [drum, bass, sparkle.with(("amount", 0.38)), route("drums", "event:transient", "image", "contrast", 0.21, ("release", 0.18))]
        case "winter": [warm, sparkle.with(("amount", 0.31)), lyric, route("master", "intensity", "image", "light", 0.18, ("attack", 0.35))]
        case "vocalist": [eye, lyric, route("vocals", "event:vocal-entrance", "visor", "y", -0.028, ("offset", -0.14), ("attack", 0.11)),
                          route("vocals", "intensity", "image", "light", 0.18, ("attack", 0.45))]
        case "instrumental": [anticipation, drum, warm, sparkle, bass]
        case "reduced-motion": [route("master", "intensity", "image", "light", 0.11, ("attack", 0.85), ("release", 1.6)),
                                route("instrument", "centroid", "image", "hue", 0.10, ("inputMin", 180), ("inputMax", 3800), ("attack", 0.9), ("release", 1.8))]
        default: []
        }
        return rows.map(PyValue.dict)
    }

    /// The measurements of each stem.
    struct Evidence {
        struct Source {
            let row: PyDict, id, role: String, offset: Double
            let features: [String: [Double]]
            let events: [PyValue]
        }
        let step, duration: Double
        let sources: [Source]

        init?(_ value: PyValue?, numbers: (PyValue?) -> [Double]?) {
            guard let value, let step = value["stepUs"]?.number, let duration = value["durationUs"]?.number, let rows = value["sources"]?.listValue else { return nil }
            self.step = step
            self.duration = duration
            sources = rows.compactMap { row in
                guard let row = row.dictValue, let id = row["id"]?.string, let role = row["role"]?.string else { return nil }
                let features = row["features"]?.dictValue ?? PyDict()
                return Source(row: row, id: id, role: role, offset: row.number("offsetUs", 0),
                              features: Dictionary(uniqueKeysWithValues: features.keys.compactMap { key in numbers(features[key]).map { (key, $0) } }),
                              events: row["events"]?.listValue ?? [])
            }
        }

        func source(_ name: String) -> Source? {
            if let exact = sources.first(where: { $0.id == name }) { return exact }
            let related = ["vocals": ["backing-vocals"], "percussion": ["drums"],
                           "instrument": ["piano", "guitar", "keyboards", "synth", "strings", "brass", "accompaniment"]]
            for role in [name] + (related[name] ?? []) {
                if let found = sources.first(where: { $0.role == role }) { return found }
            }
            guard ["drums", "bass", "percussion", "instrument"].contains(name) else { return nil }
            return sources.first { $0.role == "accompaniment" } ?? sources.first { $0.id == "master" }
        }

        /// A feature on the master clock, zero outside it (`numpy.interp`).
        func signal(_ source: Source, _ field: String, _ times: [Double]) -> [Double] {
            interpolate(source.features[field]!, times, step: step, offset: source.offset)
        }
    }

    /// `numpy.interp` on an even grid. Its arm64 build fuses the last step.
    static func interpolate(_ values: [Double], _ times: [Double], step: Double, offset: Double) -> [Double] {
        guard !values.isEmpty else { return times.map { _ in 0 } }
        let at = { (i: Int) in Double(i) * step + offset }, last = values.count - 1
        return times.map { x in
            guard x >= at(0), x <= at(last) else { return 0 }
            var j = min(last, max(0, Int(((x - offset) / step).rounded(.down))))
            while j < last, at(j + 1) <= x { j += 1 }
            while j > 0, at(j) > x { j -= 1 }
            if at(j) == x || j == last { return values[j] }
            return values[j].addingProduct((values[j + 1] - values[j]) / (at(j + 1) - at(j)), x - at(j))
        }
    }

    /// One route's curve, in the precision NumPy keeps it in: single for events, double for features.
    static func curve(_ evidence: Evidence, _ source: Evidence.Source, _ row: PyDict) -> [Float] {
        let step = evidence.step, count = max(2, 1 + Int((evidence.duration / step).rounded(.up)))
        let times = (0..<count).map { Double($0) * step }, offset = row.number("offset", 0), feature = row.text("feature")
        guard feature.hasPrefix("event:") else {
            let shift = (offset * 1e6).rounded(.toNearestOrEven)
            return shape(evidence.signal(source, feature, times.map { $0 - shift }), row, evidence, times)
        }
        var values = [Float](repeating: 0, count: count)
        let hold = max(1, Int((row.number("hold", 0) * 1e6 / step).rounded(.up)))
        for event in source.events where event["kind"]?.string == String(feature.dropFirst(6)) && event["confidence"]!.number! >= row.number("minConfidence", 0) {
            let index = pyRoundInt((event["time"]!.number! + offset * 1e6) / step)
            guard index < count, index + hold > 0 else { continue }
            for i in max(0, index)..<min(count, index + hold) { values[i] = max(values[i], Float(event["strength"]!.number!)) }
        }
        return shape(values, row, evidence, times)
    }

    private static func shape<T: BinaryFloatingPoint>(_ raw: [T], _ row: PyDict, _ evidence: Evidence, _ times: [Double]) -> [Float] {
        func scalar(_ key: String) -> Double { row.number(key, 0) }
        func clip(_ v: T) -> T { min(1, max(0, v)) }
        let low = T(scalar("inputMin")), range = T(scalar("inputMax") - scalar("inputMin"))
        var values = raw.map { clip(($0 - low) / range) }
        if row.flag("invert") { values = values.map { 1 - $0 } }
        let threshold = pyMax(scalar("threshold"), scalar("deadZone"))
        if scalar("hysteresis") != 0 {
            var active = false
            let lower = pyMax(0, threshold - scalar("hysteresis"))
            for i in values.indices {
                active = values[i] > T(active ? lower : threshold)
                if !active { values[i] = 0 }
            }
        } else { values = values.map { max(0, ($0 - T(threshold)) / T(1 - threshold)) } }
        let gain = T(scalar("gain")), bias = T(scalar("bias"))
        values = values.map { clip($0 * gain + bias) }
        switch row.text("response") {
        case "soft": values = values.map { ($0 * $0) * (3 - 2 * $0) }
        case "exponential": values = values.map { $0 * $0 }
        case "logarithmic":
            let single = T.self == Float.self
            values = values.map { v in
                let x = 9 * v
                return (single ? T(log1pf(Float(x))) : T(log1p(Double(x)))) / T(log(10.0))
            }
        case "compressed": values = values.map { $0.squareRoot() }
        case "custom":
            var points: [Double: Double] = [0: 0, 1: 1]
            for pair in row["curve"]?.listValue ?? [] { points[pair.listValue![0].number!] = pair.listValue![1].number! }
            let knots = points.sorted { $0.key < $1.key }
            return finish(values.map { v -> Double in
                let x = Double(v), j = knots.lastIndex { $0.key <= x } ?? 0
                if j == knots.count - 1 || knots[j].key == x { return knots[j].value }
                return knots[j].value.addingProduct((knots[j + 1].value - knots[j].value) / (knots[j + 1].key - knots[j].key), x - knots[j].key)
            }, row, evidence, times)
        default: break
        }
        return finish(values, row, evidence, times)
    }

    private static func finish<T: BinaryFloatingPoint>(_ start: [T], _ row: PyDict, _ evidence: Evidence, _ times: [Double]) -> [Float] {
        func scalar(_ key: String) -> Double { row.number(key, 0) }
        var values = start
        if row.flag("signed") {
            for i in values.indices { let s = sin(times[i] * 1e-6 * 15 + 0.7); values[i] = T(Double(values[i]) * (s > 0 ? 1 : s < 0 ? -1 : 0)) }
        }
        if row["gateSource"]!.truthy, let gate = evidence.source(row.text("gateSource")), gate.features[row.text("gateFeature")] != nil {
            for (i, sample) in evidence.signal(gate, row.text("gateFeature"), times).enumerated() {
                let scale = min(1, max(0, sample))
                values[i] = T(Double(values[i]) * (row.flag("gateInvert") ? 1 - 0.8 * scale : scale))
            }
        }
        let step = evidence.step / 1e6
        if scalar("attack") != 0 || scalar("release") != 0 { return level(smooth(values.map(Double.init), step, scalar("attack"), scalar("release")), row, step) }
        return level(values, row, step)
    }

    private static func level<T: BinaryFloatingPoint>(_ start: [T], _ row: PyDict, _ step: Double) -> [Float] {
        let smoothing = row.number("smoothing", 0)
        if smoothing != 0 { return end(smooth(start.map(Double.init), step, smoothing, smoothing), row, step) }
        return end(start, row, step)
    }

    private static func end<T: BinaryFloatingPoint>(_ start: [T], _ row: PyDict, _ step: Double) -> [Float] {
        var values = start
        let slew = row.number("slew", 0)
        if slew != 0 {
            let limit = T(step * slew)
            for i in values.indices.dropFirst() { values[i] = max(values[i - 1] - limit, min(values[i - 1] + limit, values[i])) }
        }
        let low = T(row.number("outputMin", 0)), range = T(row.number("outputMax", 1) - row.number("outputMin", 0))
        return values.map { Float(low + $0 * range) }
    }

    /// `stem_evidence.smooth`.
    static func smooth(_ samples: [Double], _ step: Double, _ attack: Double, _ release: Double) -> [Float] {
        let up = 1 - exp(-step / pyMax(0.001, attack)), down = 1 - exp(-step / pyMax(0.001, release))
        var value = 0.0
        return samples.map { sample in
            value += (sample - value) * (sample > value ? up : down)
            return Float(value)
        }
    }

    /// The fewest points that keep the curve within 0.002.
    static func points(_ values: [Float], _ step: PyValue) -> PyValue {
        func point(_ index: Int, _ y: Double) -> PyValue {
            let time: PyValue = step.integer.map { .int(index * $0) } ?? .float(Double(index) * step.number!)
            return .dict(PyDict([("time", index == 0 && values.count > 1 ? 0 : time), ("value", .float(pyRound(y, 5)))]))
        }
        var y = Double(values[0]), result = [point(0, y)], start = 0, low = -Double.infinity, high = Double.infinity
        let tolerance = 0.0018
        for end in 1..<values.count {
            let value = Double(values[end])
            if pyMax(low, (value - y - tolerance) / Double(end - start)) > pyMin(high, (value - y + tolerance) / Double(end - start)) {
                y += (low + high) / 2 * Double(end - 1 - start)
                result.append(point(end - 1, y))
                (start, low, high) = (end - 1, -.infinity, .infinity)
            }
            low = pyMax(low, (value - y - tolerance) / Double(end - start))
            high = pyMin(high, (value - y + tolerance) / Double(end - start))
        }
        let length = Double(values.count - 1 - start)
        y += pyMin(high, pyMax(low, (Double(values.last!) - y) / length)) * length
        result.append(point(values.count - 1, y))
        return .list(result)
    }

    struct Compiled { var signals: [PyValue] = [], routes: [String: [PyDict]] = [:], unavailable: [PyValue] = [] }

    static func compile(_ evidence: Evidence, _ step: PyValue, _ settings: PyDict) -> Compiled {
        var result = Compiled()
        for (index, raw) in (settings["automationRoutes"]?.listValue ?? routes(settings.text("automationPreset"))).prefix(48).enumerated() {
            guard var row = sanitise(raw), row.flag("enabled") else { continue }
            let source = evidence.source(row.text("source"))
            var field = row.text("feature")
            if let source, ["master", "accompaniment"].contains(source.role), row.text("source") == "bass", field == "intensity" {
                row = row.with(("feature", "bass"), ("inputMax", 0.12), ("amount", .float(row.number("amount", 0) * 0.65)))
                field = "bass"
            }
            guard let source, source.features[field] != nil || field.hasPrefix("event:") else {
                result.unavailable.append(.str("\(row.text("source")) · \(field)"))
                continue
            }
            let name = PyValue.str("route-\(index)")
            result.signals.append(.dict(PyDict([("id", name), ("stem", .str(source.role)), ("stemID", .str(source.id)), ("feature", .str(field)),
                                                ("values", points(curve(evidence, source, row), step))])))
            result.routes[row.text("layer"), default: []].append(PyDict([
                ("signal", name), ("parameter", row["parameter"]!), ("combine", row["combine"]!), ("amount", row["amount"]!),
                ("priority", .int(Int(row.number("priority", 0)))), ("automated", true)]))
        }
        return result
    }
}
