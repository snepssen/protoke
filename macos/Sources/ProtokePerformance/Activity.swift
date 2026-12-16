import Foundation

public struct ActivityReport: Codable, Sendable {
    public let detector: String
    public let domain: String
    /// Accompaniment statistic used by the domain switch: median master-minus-vocal level (dB) where
    /// the vocal is louder than its median. Nil without a separate vocal source.
    public let accompanimentDB: Double?
    public let activeSeconds: Double
    public let regions: Int
}

/// Vocal activity from acoustic channels, independent of any recogniser: a CTC blank or an absent
/// word never removes activity.  Two detectors with a domain switch measured on the recording:
///
/// - `model`: logistic regression on recording-relative features of one vocal source (and the
///   master), fitted on development excerpts 01–05 (E8b). Suits separated or generated stems, which
///   always carry bleed and reverberation, so their quiet floor sits well above digital silence.
/// - `fallback`: the E7e deterministic rule (level above a rolling noise floor, plus voicing,
///   frication or spectral change). Suits dry recordings with true silence between phrases.
///
/// The switch looks at the recording, not at whether stems were supplied: a song's master is much
/// louder than its vocal source (accompaniment), whether the vocal was supplied or separated; a dry
/// speech or a-cappella take is not. Without a separate vocal source the model runs.
public struct ActivityDetector: Codable, Sendable {
    public var weights: [String: Double]
    public var mean: [String: Double]
    public var scale: [String: Double]
    public var intercept: Double
    public var threshold: Double
    public var fallbackLevel = 6.0
    public var fallbackHiLo = -20.0
    /// Below this master-minus-vocal level (dB) the recording counts as dry (no accompaniment).
    public var accompanimentSwitch = 6.0
    public var minimumRegion = 0.08
    public var fitted: String

    public static let features = ["level", "low", "high", "flatness", "flux", "hilo", "voicing", "masterMinusVocal", "nonBlank"]

    public init(weights: [String: Double], mean: [String: Double], scale: [String: Double], intercept: Double,
                threshold: Double, fitted: String) {
        self.weights = weights
        self.mean = mean
        self.scale = scale
        self.intercept = intercept
        self.threshold = threshold
        self.fitted = fitted
    }

    static func percentile(_ values: [Float], _ q: Double) -> Double {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return 0 }
        let position = q / 100 * Double(sorted.count - 1)
        let lower = Int(position), upper = min(sorted.count - 1, lower + 1)
        return Double(sorted[lower]) + (Double(sorted[upper]) - Double(sorted[lower])) * (position - Double(lower))
    }

    /// Rolling 10th percentile over `window` frames (centred), sampled every 25 frames and interpolated.
    static func rollingFloor(_ x: [Float], window: Int) -> [Float] {
        guard !x.isEmpty else { return [] }
        let step = 25
        var anchors = [(Int, Float)]()
        var i = 0
        while i < x.count {
            let a = max(0, i - window / 2), b = min(x.count, i + window / 2 + 1)
            anchors.append((i, Float(percentile(Array(x[a..<b]), 10))))
            i += step
        }
        if anchors.last!.0 != x.count - 1 {
            let a = max(0, x.count - 1 - window / 2)
            anchors.append((x.count - 1, Float(percentile(Array(x[a..<x.count]), 10))))
        }
        var out = [Float](repeating: 0, count: x.count)
        for k in 0..<(anchors.count - 1) {
            let (i0, v0) = anchors[k], (i1, v1) = anchors[k + 1]
            for j in i0...i1 { out[j] = v0 + (v1 - v0) * Float(j - i0) / Float(max(1, i1 - i0)) }
        }
        return out
    }

    public func detect(_ c: PerformanceChannels) -> (active: [Bool], probability: [Float], report: ActivityReport) {
        let loud = Self.percentile(c.level, 95)
        let median = Self.percentile(c.level, 50)
        let accompaniment: Double? = c.masterLevel.map { master in
            Self.percentile(c.level.indices.filter { Double(c.level[$0]) > median }.map { master[$0] - c.level[$0] }, 50)
        }
        let dry = accompaniment.map { $0 < accompanimentSwitch } ?? false
        var active = [Bool](repeating: false, count: c.count)
        var probability = [Float](repeating: 0, count: c.count)
        if dry {
            let local = Self.rollingFloor(c.level, window: Int(5.0 / c.hop))
            let flux = Self.percentile(c.flux, 50)
            for i in 0..<c.count {
                let above = Double(c.level[i] - local[i])
                let hilo = Double(c.high[i] - c.low[i])
                active[i] = above > fallbackLevel && (c.voicing[i] > 0.5 || hilo > fallbackHiLo || Double(c.flux[i]) > flux)
                probability[i] = active[i] ? 1 : 0
            }
        } else {
            for i in 0..<c.count {
                var x = [String: Double]()
                x["level"] = Double(c.level[i]) - loud
                x["low"] = Double(c.low[i]) - loud
                x["high"] = Double(c.high[i]) - loud
                x["flatness"] = Double(c.flatness[i])
                x["flux"] = Double(c.flux[i])
                x["hilo"] = Double(c.high[i] - c.low[i])
                x["voicing"] = Double(c.voicing[i])
                x["masterMinusVocal"] = c.masterLevel.map { Double($0[i]) - Double(c.level[i]) } ?? (mean["masterMinusVocal"] ?? 0)
                x["nonBlank"] = c.nonBlank.map { Double($0[i]) } ?? (mean["nonBlank"] ?? 0)
                var z = intercept
                for (name, w) in weights {
                    z += w * ((x[name] ?? 0) - (mean[name] ?? 0)) / max(scale[name] ?? 1, 1e-9)
                }
                let p = 1 / (1 + exp(-z))
                probability[i] = Float(p)
                active[i] = p >= threshold
            }
        }
        // drop isolated regions shorter than the minimum
        let minimum = Int((minimumRegion / c.hop).rounded())
        var i = 0
        while i < active.count {
            guard active[i] else { i += 1; continue }
            var j = i
            while j < active.count, active[j] { j += 1 }
            if j - i < minimum { for k in i..<j { active[k] = false } }
            i = j
        }
        let seconds = Double(active.filter { $0 }.count) * c.hop
        let report = ActivityReport(detector: dry ? "fallback" : "model",
                                    domain: accompanimentSwitch < -1e8 ? "not switched (single model)"
                                        : accompaniment == nil ? "unknown (no vocal source)" : dry ? "dry" : "with accompaniment",
                                    accompanimentDB: accompaniment, activeSeconds: seconds, regions: Self.regions(active).count)
        return (active, probability, report)
    }

    public static func regions(_ active: [Bool]) -> [Range<Int>] {
        var out = [Range<Int>](), i = 0
        while i < active.count {
            guard active[i] else { i += 1; continue }
            var j = i
            while j < active.count, active[j] { j += 1 }
            out.append(i..<j)
            i = j
        }
        return out
    }
}

public enum EventBuilder {
    /// Spans inside `[lo, hi)` not covered by any word, at least `minimum` seconds long.
    public static func uncovered(_ lo: Double, _ hi: Double, words: [TimedWord], minimum: Double) -> [AcousticEvent.Interval] {
        var cursor = lo
        var out = [AcousticEvent.Interval]()
        for w in words.sorted(by: { $0.start < $1.start }) where w.end > lo && w.start < hi {
            if w.start - cursor >= minimum { out.append(.init(start: cursor, end: w.start)) }
            cursor = max(cursor, w.end)
        }
        if hi - cursor >= minimum { out.append(.init(start: cursor, end: hi)) }
        return out
    }

    public static func events(channels c: PerformanceChannels, active: [Bool], probability: [Float], words: [TimedWord],
                              repetitions: [RepetitionGroup], sampleRate: Int, source: String) -> ([AcousticEvent], [AcousticEvent.Interval]) {
        var events = [AcousticEvent]()
        var unexplained = [AcousticEvent.Interval]()
        let fluxMedian = ActivityDetector.percentile(c.flux, 50)
        let fluxHigh = ActivityDetector.percentile(c.flux, 90)
        for region in ActivityDetector.regions(active) {
            let start = c.time(region.lowerBound), end = c.time(region.upperBound)
            let sample = { (t: Double) in Int64((t * Double(sampleRate)).rounded()) }
            var voiced = [AcousticEvent.Interval](), unvoiced = [AcousticEvent.Interval]()
            var k = region.lowerBound
            while k < region.upperBound {
                let isVoiced = c.voicing[k] > 0.5 && c.f0[k] > 0
                var m = k
                while m < region.upperBound, (c.voicing[m] > 0.5 && c.f0[m] > 0) == isVoiced { m += 1 }
                let interval = AcousticEvent.Interval(start: c.time(k), end: c.time(m))
                if isVoiced { voiced.append(interval) } else { unvoiced.append(interval) }
                k = m
            }
            let hz = region.compactMap { c.voicing[$0] > 0.5 && c.f0[$0] > 0 ? Double(c.f0[$0]) : nil }.sorted()
            var pitch: AcousticEvent.Pitch?
            if hz.count >= 3 {
                let median = hz[hz.count / 2]
                let low = hz[max(0, Int(Double(hz.count) * 0.05))], high = hz[min(hz.count - 1, Int(Double(hz.count) * 0.95))]
                let stride = max(1, Int((0.05 / c.hop).rounded()))
                let contour = Swift.stride(from: region.lowerBound, to: region.upperBound, by: stride).compactMap { i -> [Double]? in
                    c.voicing[i] > 0.5 && c.f0[i] > 0 ? [(c.time(i) * 1000).rounded() / 1000, Double(c.f0[i]).rounded()] : nil
                }
                pitch = .init(medianHz: median, rangeSemitones: 12 * log2(high / low), contour: contour)
            }
            var onsets = [Double]()
            for i in (region.lowerBound + 1)..<max(region.lowerBound + 1, region.upperBound - 1)
            where Double(c.flux[i]) > fluxHigh && c.flux[i] >= c.flux[i - 1] && c.flux[i] >= c.flux[i + 1] {
                if let last = onsets.last, c.time(i) - last < 0.06 { continue }
                onsets.append(c.time(i))
            }
            let linked = words.indices.filter { words[$0].end > start && words[$0].start < end }
            let gaps = uncovered(start, end, words: words, minimum: 0.12)
            unexplained += uncovered(start, end, words: words, minimum: 0.25)
            let covered = linked.reduce(0.0) { $0 + max(0, min(end, words[$1].end) - max(start, words[$1].start)) }
            let lexical = min(1, covered / max(end - start, 1e-3))
            let voicedShare = voiced.reduce(0.0) { $0 + $1.end - $1.start } / max(end - start, 1e-3)
            let longestVoiced = voiced.map { $0.end - $0.start }.max() ?? 0
            let sustained = (1 - lexical) * (longestVoiced >= 0.6 ? 1 : 0)
            let unvoicedSound = (1 - lexical) * (1 - voicedShare)
            let rest = max(0, 1 - lexical - sustained - unvoicedSound)
            let groups = repetitions.indices.filter { repetitions[$0].end > start && repetitions[$0].start < end }
            let meanP = region.reduce(0.0) { $0 + Double(probability[$1]) } / Double(region.count)
            events.append(AcousticEvent(
                id: "event:\(sample(start))", start: start, end: end, startSample: sample(start), endSample: sample(end),
                boundaryUncertainty: c.hop * 2, detectionConfidence: (meanP * 1000).rounded() / 1000, streams: [source],
                voiced: voiced, unvoiced: unvoiced, pitch: pitch,
                peakLevel: Double(region.map { c.level[$0] }.max() ?? -120),
                meanCentroidHz: region.reduce(0.0) { $0 + Double(c.centroid[$1]) } / Double(region.count),
                meanFlux: region.reduce(0.0) { $0 + Double(c.flux[$1]) } / Double(region.count) - fluxMedian,
                articulationOnsets: onsets, linkedWords: linked, unlabelled: gaps, repetitionGroups: groups,
                classification: ["lexical": round(lexical * 1000) / 1000, "sustained": round(sustained * 1000) / 1000,
                                 "unvoiced": round(unvoicedSound * 1000) / 1000, "unidentified": round(rest * 1000) / 1000]))
        }
        return (events, unexplained)
    }
}

extension ActivityDetector {
    /// Production weights (E8b). Replaced by the development fit in `ActivityWeights.swift` when present.
    public static var production: ActivityDetector { ActivityWeights.fitted }
}
