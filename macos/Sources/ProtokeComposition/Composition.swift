import Foundation

/// A render recipe on the project's microsecond clock. Paths refer to local, prepared assets.
public struct Composition: Codable, Sendable {
    public let version: Int
    public let width: Int
    public let height: Int
    public let frameRate: Rate
    public let duration: Int64
    public let seed: UInt32
    public let layers: [Layer]
    public let signals: [Signal]?
    public let cues: [Cue]?
    public let automationIntensity: Double?

    public struct Cue: Codable, Sendable {
        public let word: Int
        public let text: String
        public let start: Int64
        public let end: Int64
        public let offset: Int
        public let length: Int

        public var activeText: String? {
            guard offset >= 0, length > 0 else { return nil }
            let bytes = text.utf8
            guard offset <= bytes.count, length <= bytes.count - offset else { return nil }
            let lower = bytes.index(bytes.startIndex, offsetBy: offset)
            let upper = bytes.index(lower, offsetBy: length)
            guard let start = String.Index(lower, within: text),
                  let end = String.Index(upper, within: text),
                  text.indices.contains(start), end == text.endIndex || text.indices.contains(end) else { return nil }
            return String(text[start..<end])
        }
    }

    public func activeCue(at time: Int64) -> Cue? {
        cues?.last(where: { $0.start <= time && time < $0.end })
    }

    public struct Rate: Codable, Sendable {
        public let numerator: Int
        public let denominator: Int

        public func time(for frame: Int) -> Int64 {
            Int64(frame) * Int64(denominator) * 1_000_000 / Int64(numerator)
        }

        public func frame(at time: Int64) -> Int {
            let scale = Int64(denominator) * 1_000_000
            return Int(((max(0, time) + 1) * Int64(numerator) - 1) / scale)
        }
    }

    public enum Kind: String, Codable, Sendable { case image, video, text, visor, waveform, solid, particles }
    public enum Parameter: String, Codable, Sendable { case x, y, scale, rotation, opacity, glow, distortion, blur, emission, exposure, contrast, saturation, hue, vignette, light, fall }
    public enum Combine: String, Codable, Sendable { case add, multiply, max, min, replace }
    public enum Stem: String, Codable, Sendable { case master, vocals, drums, bass, instrument }

    public struct Signal: Codable, Sendable {
        public let id: String
        public let stem: String
        public let stemID: String?
        public let feature: String
        public let values: [Point]
    }

    public struct Point: Codable, Sendable {
        public let time: Int64
        public let value: Double
    }

    public struct Route: Codable, Sendable {
        public let signal: String
        public let parameter: Parameter
        public let combine: Combine
        public let amount: Double
        public let priority: Int?
        public let automated: Bool?
    }

    public struct AutomationPatch: Decodable, Sendable {
        public let signals: [Signal]
        public let routes: [String: [Route]]
        public let unavailable: [String]
    }

    public struct Layer: Codable, Sendable {
        public let kind: Kind
        public let asset: String?
        public let rect: [Double]?
        public let color: [Double]?
        public let values: [String: Double]?
        public let curves: [String: [Point]]?
        public let routes: [Route]?
        public let blend: String?
        public let mask: String?
        public let ambient: Bool?
        public let lightColor: [Double]?

        public func value(_ parameter: Parameter, at time: Int64, signals: [String: Signal], intensity: Double = 1, override: [Route]? = nil) -> Double {
            let name = parameter.rawValue
            let fallback = parameter == .scale || parameter == .opacity || parameter == .emission ? 1.0 : 0.0
            var value = curves?[name].flatMap { Composition.sample($0, at: time) } ?? values?[name] ?? fallback
            for route in override ?? routes ?? [] where route.parameter == parameter {
                guard let signal = signals[route.signal],
                      let sample = Composition.sample(signal.values, at: time) else { continue }
                let effect = sample * route.amount
                let mix = route.automated == true ? min(1.5, max(0, intensity)) : 1
                let next: Double
                switch route.combine {
                case .add: next = value + effect
                case .multiply: next = value * (1 + effect)
                case .max: next = max(value, effect)
                case .min: next = min(value, effect)
                case .replace: next = effect
                }
                value += (next - value) * mix
            }
            let limits: ClosedRange<Double> = switch parameter {
            case .x, .y: -0.5...0.5
            case .scale: 0.1...4
            case .rotation: -3.15...3.15
            case .opacity, .vignette, .light: 0...1
            case .glow, .emission: 0...2
            case .distortion: -6...6
            case .blur: 0...12
            case .exposure: -0.65...0.65
            case .contrast, .saturation: -0.85...1.5
            case .hue: -6.3...6.3
            case .fall: -2...2
            }
            return min(limits.upperBound, max(limits.lowerBound, value.isFinite ? value : fallback))
        }
    }

    public enum Invalid: LocalizedError {
        case recipe, layer(Int), route(String)
        public var errorDescription: String? {
            switch self {
            case .recipe: "Invalid composition dimensions, rate, duration, signals or version."
            case .layer(let index): "Layer \(index + 1) has invalid geometry or automation."
            case .route(let signal): "A modulation route references an unavailable signal (\(signal))."
            }
        }
    }

    public var frameCount: Int {
        let scale = Int64(frameRate.denominator) * 1_000_000
        return Int((duration * Int64(frameRate.numerator) + scale - 1) / scale)
    }

    public var signalIndex: [String: Signal] {
        Dictionary(uniqueKeysWithValues: (signals ?? []).map { ($0.id, $0) })
    }

    public func validate() throws {
        func validCurve(_ curve: [Point]) -> Bool {
            !curve.isEmpty && curve.allSatisfy { $0.time >= 0 && $0.value.isFinite && abs($0.value) <= 64 }
                && zip(curve, curve.dropFirst()).allSatisfy { $0.time < $1.time }
        }
        let signals = signals ?? []
        let ids = Set(signals.map(\.id))
        guard version == 1, (2...4096).contains(width), (2...4096).contains(height),
              width.isMultiple(of: 2), height.isMultiple(of: 2),
              (1...240_000).contains(frameRate.numerator), (1...10_000).contains(frameRate.denominator),
              Double(frameRate.numerator) / Double(frameRate.denominator) <= 240,
              (1...43_200_000_000).contains(duration), !layers.isEmpty, layers.count <= 64,
              ids.count == signals.count, signals.allSatisfy({ !$0.id.isEmpty && validCurve($0.values) }),
              (cues ?? []).allSatisfy({ 0 <= $0.start && $0.start < $0.end && $0.end <= duration
                                                    && $0.word >= 0 && $0.activeText != nil })
        else { throw Invalid.recipe }
        for (index, layer) in layers.enumerated() {
            if let rect = layer.rect, rect.count != 4 || !rect.allSatisfy({ $0.isFinite && abs($0) <= 16 })
                || rect[2] <= 0 || rect[3] <= 0 { throw Invalid.layer(index) }
            if let accent = layer.lightColor, accent.count != 3 || !accent.allSatisfy({ (0...1).contains($0) }) {
                throw Invalid.layer(index)
            }
            if (layer.routes?.count ?? 0) > 48 { throw Invalid.layer(index) }
            if let color = layer.color, color.count != 4 || !color.allSatisfy({ (0...1).contains($0) }) {
                throw Invalid.layer(index)
            }
            if !(layer.curves ?? [:]).allSatisfy({ Parameter(rawValue: $0.key) != nil && validCurve($0.value) })
                || !(layer.values ?? [:]).allSatisfy({ Parameter(rawValue: $0.key) != nil && abs($0.value) <= 64 }) {
                throw Invalid.layer(index)
            }
            for route in layer.routes ?? [] where !ids.contains(route.signal) || abs(route.amount) > 64 || !route.amount.isFinite {
                throw Invalid.route(route.signal)
            }
            if [.image, .video, .text, .visor, .waveform].contains(layer.kind),
               layer.asset?.isEmpty != false { throw Invalid.layer(index) }
        }
    }

    static func sample(_ points: [Point], at time: Int64) -> Double? {
        guard let first = points.first, let last = points.last else { return nil }
        if time <= first.time { return first.value }
        if time >= last.time { return last.value }
        var lower = 0
        var upper = points.count - 1
        while upper - lower > 1 {
            let middle = (upper + lower) / 2
            if points[middle].time <= time { lower = middle } else { upper = middle }
        }
        let a = points[lower], b = points[upper]
        return a.value + (b.value - a.value) * Double(time - a.time) / Double(b.time - a.time)
    }
}
