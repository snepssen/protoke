import Foundation

/// Frame-rate acoustic channels of one vocal source on the master clock (`hop` seconds per frame).
/// Levels are dB; `voicing` is in [0, 1]; `f0` is Hz with 0 where unvoiced; `nonBlank` is the music
/// model's per-frame probability of a character (resampled), absent without the model.
public struct PerformanceChannels: Codable, Sendable {
    public var origin: Double
    public var hop: Double
    public var level: [Float]
    public var low: [Float]
    public var high: [Float]
    public var flatness: [Float]
    public var flux: [Float]
    public var centroid: [Float]
    public var f0: [Float]
    public var voicing: [Float]
    public var masterLevel: [Float]?
    public var nonBlank: [Float]?

    public init(origin: Double, hop: Double, level: [Float], low: [Float], high: [Float], flatness: [Float], flux: [Float],
                centroid: [Float], f0: [Float], voicing: [Float], masterLevel: [Float]? = nil, nonBlank: [Float]? = nil) {
        self.origin = origin
        self.hop = hop
        self.level = level
        self.low = low
        self.high = high
        self.flatness = flatness
        self.flux = flux
        self.centroid = centroid
        self.f0 = f0
        self.voicing = voicing
        self.masterLevel = masterLevel
        self.nonBlank = nonBlank
    }

    public var count: Int { level.count }
    public func time(_ i: Int) -> Double { origin + Double(i) * hop }
    public func frame(_ t: Double) -> Int { max(0, min(count - 1, Int(((t - origin) / hop).rounded()))) }
}

public struct AcousticEvent: Codable, Sendable {
    public struct Interval: Codable, Sendable { public let start: Double; public let end: Double }
    public struct Pitch: Codable, Sendable {
        public let medianHz: Double
        public let rangeSemitones: Double
        /// (time, Hz) every 50 ms where voiced.
        public let contour: [[Double]]
    }
    public let id: String
    public let start: Double
    public let end: Double
    public let startSample: Int64
    public let endSample: Int64
    public let boundaryUncertainty: Double
    public let detectionConfidence: Double
    public let streams: [String]
    public let voiced: [Interval]
    public let unvoiced: [Interval]
    public let pitch: Pitch?
    public let peakLevel: Double
    public let meanCentroidHz: Double
    public let meanFlux: Double
    public let articulationOnsets: [Double]
    public let linkedWords: [Int]
    public let unlabelled: [Interval]
    public let repetitionGroups: [Int]
    /// Heuristic, uncalibrated class shares: lexical, sustained, unvoiced, unidentified.
    public let classification: [String: Double]
}

public struct PerformanceTimeline: Codable, Sendable {
    public static let schema = "protoke.acoustic-performance/2"
    public let schema: String
    public let sampleRate: Int
    public let duration: Double
    public let provenance: [String: String]
    public let channels: PerformanceChannels
    public let words: [TimedWord]
    public let events: [AcousticEvent]
    public let repetitions: [RepetitionGroup]
    public let passages: [ArbitrationPassage]
    public let unexplained: [AcousticEvent.Interval]
    public let activity: ActivityReport
    public let counts: [String: Int]
    public let cost: [String: Double]

    public init(schema: String, sampleRate: Int, duration: Double, provenance: [String: String], channels: PerformanceChannels,
                words: [TimedWord], events: [AcousticEvent], repetitions: [RepetitionGroup], passages: [ArbitrationPassage],
                unexplained: [AcousticEvent.Interval], activity: ActivityReport, counts: [String: Int], cost: [String: Double]) {
        self.schema = schema
        self.sampleRate = sampleRate
        self.duration = duration
        self.provenance = provenance
        self.channels = channels
        self.words = words
        self.events = events
        self.repetitions = repetitions
        self.passages = passages
        self.unexplained = unexplained
        self.activity = activity
        self.counts = counts
        self.cost = cost
    }
}
