import Foundation

public enum BoundaryBenchmark {
    public enum Level: String { case phone, syllable, word }

    public struct ErrorSummary: Codable, Equatable, Sendable {
        public let meanMilliseconds: Double
        public let medianMilliseconds: Double
        public let p90Milliseconds: Double
        public let p95Milliseconds: Double
        public let p99Milliseconds: Double
        public let medianSignedMilliseconds: Double
        public let within20ms: Int
        public let within50ms: Int
        public let within100ms: Int
        public let errorsOver500ms: Int
        public let errorsOver1s: Int
        public let errorsOver2s: Int
        public let errorsOver10s: Int

        init(_ errors: [Double]) {
            let magnitudes = errors.map(abs)
            let sorted = magnitudes.sorted()
            func percentile(_ position: Double, in sorted: [Double]) -> Double {
                let index = Double(sorted.count - 1) * position
                let low = Int(index.rounded(.down))
                let high = min(low + 1, sorted.count - 1)
                return sorted[low] + (sorted[high] - sorted[low]) * (index - Double(low))
            }
            meanMilliseconds = magnitudes.reduce(0, +) / Double(errors.count)
            medianMilliseconds = percentile(0.5, in: sorted)
            p90Milliseconds = percentile(0.9, in: sorted)
            p95Milliseconds = percentile(0.95, in: sorted)
            p99Milliseconds = percentile(0.99, in: sorted)
            medianSignedMilliseconds = percentile(0.5, in: errors.sorted())
            within20ms = magnitudes.count { $0 <= 20 }
            within50ms = magnitudes.count { $0 <= 50 }
            within100ms = magnitudes.count { $0 <= 100 }
            errorsOver500ms = magnitudes.count { $0 > 500 }
            errorsOver1s = magnitudes.count { $0 > 1000 }
            errorsOver2s = magnitudes.count { $0 > 2000 }
            errorsOver10s = magnitudes.count { $0 > 10000 }
        }
    }

    public struct Measurement: Codable, Equatable, Sendable {
        public let referenceUnits: Int
        public let measuredUnits: Int
        public let onset: ErrorSummary?
        public let offset: ErrorSummary?
    }

    public struct Comparison: Codable, Equatable, Sendable {
        public let baseline: Measurement?
        public let acoustic: Measurement
    }

    public static func compare(_ report: PhoneticAlignment, reference: [String: SampleSpan],
                               baseline: [String: SampleSpan]? = nil, level: Level) throws -> Comparison {
        func valid(_ spans: [String: SampleSpan]) -> Bool {
            spans.values.allSatisfy { 0 <= $0.start && $0.start < $0.end && $0.end <= report.sampleCount }
        }
        let words = report.lines.flatMap(\.words)
        let syllables = words.flatMap(\.syllables)
        let units: [(String, SampleSpan?)]
        switch level {
        case .word: units = words.map { ($0.id, $0.span) }
        case .syllable: units = syllables.map { ($0.id, $0.span) }
        case .phone: units = syllables.flatMap(\.phones).map { ($0.id, $0.span) }
        }
        guard !reference.isEmpty, valid(reference), baseline.map(valid) ?? true,
              Set(reference.keys).isSubset(of: Set(units.map(\.0))),
              baseline.map({ Set($0.keys).isSubset(of: Set(reference.keys)) }) ?? true else {
            throw PhoneticError.invalid("Benchmark ranges must use matching IDs and the report sample timebase.")
        }
        let actual = Dictionary(uniqueKeysWithValues: units.compactMap { id, span in span.map { (id, $0) } })
        func measure(_ results: [String: SampleSpan]) -> Measurement {
            var onsets = [Double]()
            var offsets = [Double]()
            for id in reference.keys.sorted() {
                guard let result = results[id], let truth = reference[id] else { continue }
                onsets.append(Double(result.start - truth.start) * 1000 / Double(report.sampleRate))
                offsets.append(Double(result.end - truth.end) * 1000 / Double(report.sampleRate))
            }
            return Measurement(referenceUnits: reference.count, measuredUnits: onsets.count,
                               onset: onsets.isEmpty ? nil : ErrorSummary(onsets),
                               offset: offsets.isEmpty ? nil : ErrorSummary(offsets))
        }
        return Comparison(baseline: baseline.map(measure), acoustic: measure(actual))
    }
}
