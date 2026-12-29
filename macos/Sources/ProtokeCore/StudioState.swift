import Foundation

public struct Song: Decodable, Identifiable, Sendable {
    /// A stem that was supplied for this song, on its master's clock.
    public struct Stem: Codable, Sendable, Equatable {
        public let id, role, path: String
        /// When the stem starts, counted from the start of the master.
        public let offsetUs: Int
        /// It was compared with the master and is the same performance, so its length need not match.
        public let checked: Bool
        public init(id: String, role: String, path: String, offsetUs: Int = 0, checked: Bool = false) {
            (self.id, self.role, self.path, self.offsetUs, self.checked) = (id, role, path, offsetUs, checked)
        }
    }
    /// A file that goes with the song.
    public enum Asset: String, Sendable, CaseIterable { case cover, lyrics, vocals }

    public let audio: String
    public var cover: String?
    public var lyrics: String?
    public var vocals: String?
    public let alternatives: [String: [String]]?
    public var lyricsText: String?
    public var face: Bool = false
    /// The saved project that owns this audio, when it was found or imported.
    public var project: String?
    public var stems: [Stem] = []
    /// What importing the song did or noticed.
    public var notes: [String] = []
    /// Assets somebody took away. They are not looked for again.
    public private(set) var cleared: [String] = []
    /// What was found beside the song, by asset.
    public private(set) var found: [String: String] = [:]
    public var id: String { audio }
    public var name: String { URL(fileURLWithPath: audio).deletingPathExtension().lastPathComponent }

    private enum CodingKeys: String, CodingKey { case audio, cover, lyrics, vocals, alternatives, lyricsText, face, project, stems, notes, cleared }

    public init(audio: String, cover: String? = nil, lyrics: String? = nil, vocals: String? = nil,
                alternatives: [String: [String]]? = nil, lyricsText: String? = nil, face: Bool = false, project: String? = nil) {
        self.audio = audio
        self.cover = cover
        self.lyrics = lyrics
        self.vocals = vocals
        self.alternatives = alternatives
        self.lyricsText = lyricsText
        self.face = face
        self.project = project
        for (key, path) in [("cover", cover), ("lyrics", lyrics), ("vocals", vocals)] { found[key] = path }
    }

    public subscript(_ asset: Asset) -> String? {
        switch asset {
        case .cover: cover
        case .lyrics: lyrics
        case .vocals: vocals
        }
    }
    /// Whether this file was found, and not chosen by somebody.
    public func isFound(_ asset: Asset) -> Bool { self[asset] != nil && self[asset] == found[asset.rawValue] }

    /// Somebody's own choice. Without a file, the song goes without, whatever lies beside it.
    public mutating func choose(_ asset: Asset, _ path: String?) {
        switch asset {
        case .cover: cover = path
        case .lyrics: lyrics = path
        case .vocals: vocals = path
        }
        cleared.removeAll { $0 == asset.rawValue }
        if path == nil { cleared.append(asset.rawValue) }
        // Lyrics that were pasted before would come first otherwise.
        if asset == .lyrics, path != nil { lyricsText = nil }
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        audio = try data.decode(String.self, forKey: .audio)
        cover = try data.decodeIfPresent(String.self, forKey: .cover)
        lyrics = try data.decodeIfPresent(String.self, forKey: .lyrics)
        vocals = try data.decodeIfPresent(String.self, forKey: .vocals)
        alternatives = try data.decodeIfPresent([String: [String]].self, forKey: .alternatives)
        lyricsText = try data.decodeIfPresent(String.self, forKey: .lyricsText)
        face = try data.decodeIfPresent(Bool.self, forKey: .face) ?? false
        project = try data.decodeIfPresent(String.self, forKey: .project)
        stems = try data.decodeIfPresent([Stem].self, forKey: .stems) ?? []
        notes = try data.decodeIfPresent([String].self, forKey: .notes) ?? []
        cleared = try data.decodeIfPresent([String].self, forKey: .cleared) ?? []
    }

    public var input: JSONValue {
        .object(["audio": .string(audio), "cover": cover.map(JSONValue.string) ?? .null,
                 "lyrics": lyrics.map(JSONValue.string) ?? .null, "vocals": vocals.map(JSONValue.string) ?? .null,
                 "lyricsText": lyricsText.map(JSONValue.string) ?? .null,
                 "face": .bool(face), "project": project.map(JSONValue.string) ?? .null, "cleared": .array(cleared.map(JSONValue.string)),
                 "stems": .array(stems.map { .object(["id": .string($0.id), "role": .string($0.role), "path": .string($0.path),
                                                      "offsetUs": .number(Double($0.offsetUs)), "checked": .bool($0.checked)]) })])
    }
}

public struct Assets: Decodable, Sendable {
    public let items: [Song]
}

public struct JobID: Decodable, Sendable {
    public let jobId: String
}

public struct Job: Decodable, Sendable {
    public let id: String
    public let status: String
    public let stage: String
    public let progress: Double
    public let current: String
    public let itemIndex: Int
    public let log: [String]
    public let results: [String]
    public let errors: [String]
    public let review: [RenderSummary?]
    public let preparing: Bool?
    public let rendering: Bool?
    public let cancelRequested: Bool?

    public var running: Bool { status == "running" }
}

public struct RenderSummary: Decodable, Sendable {
    public let name: String
    public let output: String?
    public let cover: String?
    public let lyrics: String?
    public let duration: Double?
    public let format: String?
    public let font: String?
    public let size: String?
    public let mode: String?
    public let lyricPalette: String?
    public let partyEffect: String?
    public let motionControls: StudioSettings?
    public let waveform: String?
    public let face: Bool?
    public let vocals: Bool?
    public let remaining: Int?
    public let timed: Int?
    public let plain: Int?
    public let error: String?
    public let state: String?
    public let performance: PerformanceSummary?
    public let acousticSources: [AcousticSource]?
    public let acousticWarnings: [String]?
    public let stages: [AnalysisStage]?
    public let stageSummary: String?
}

/// What one analysis stage did for a song (`stage_health.py`).
public struct AnalysisStage: Decodable, Identifiable, Sendable {
    public let stage: String
    public let title: String
    public let status: String
    public let detail: String
    public let runtime: String?
    public let words: Int?
    public let wordsWithSounds: Int?
    public let events: Int?
    public var id: String { stage }

    public var ran: Bool { status == "succeeded" || status == "reused" }
    /// Meant to run, and did not. An unknown status counts as a shortfall.
    public var fellShort: Bool { !ran && !["disabled", "kept", "not-needed"].contains(status) }

    public var statusText: String {
        switch status {
        case "succeeded": "Ran"
        case "reused": "Saved result reused"
        case "disabled": "Off"
        case "kept": "Skipped to keep saved timing"
        case "not-needed": "Not needed"
        case "fallback": "Fallback used"
        case "model-absent": "Model not installed"
        case "model-incompatible": "Wrong model version"
        case "runtime-absent": "Not in this build"
        case "runtime-incompatible": "ONNX Runtime does not open"
        case "qualification-mismatch": "Not qualified"
        case "failed": "Failed"
        case "ready": "Ready"
        case "not-included": "Experimental, not part of this version"
        default: status
        }
    }

    public init(stage: String, title: String, status: String) {
        (self.stage, self.title, self.status, detail) = (stage, title, status, "")
        (runtime, words, wordsWithSounds, events) = (nil, nil, nil, nil)
    }
}

public struct AcousticSource: Decodable, Identifiable, Sendable {
    public let id: String
    public let role: String
    public let origin: String
    public let file: String
    public let features: [String]
    public let events: [String]
}

public struct PerformanceSummary: Decodable, Sendable {
    public let analysis: String
    public let unresolved: Int
    public let provisional: Int
    public let added: Int?
    public let repeated: Int?
    public let fragments: Int?
    public let syllables: Int?
    public let lyrics: LyricCheck?
}

/// How the supplied lyrics and the recording compare. The lyrics' words are shown either way.
public struct LyricCheck: Decodable, Sendable {
    public struct Heard: Decodable, Sendable { public let text: String, start: Double, end: Double }
    public let written, placed, heardDifferently, untimed: Int?
    /// Written lines that were not found, and heard words the lyrics do not have.
    public let omitted: [String]?
    public let unwritten: [Heard]?

    /// What to tell about it, or nil when there was nothing to compare.
    public var text: String? {
        guard let written, written > 0 else { return nil }
        let notes = [(heardDifferently ?? 0, "heard differently"), (untimed ?? 0, "without timing"), (unwritten?.count ?? 0, "heard, but not in the lyrics")]
        return (["Your lyrics are shown as written"] + notes.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }).joined(separator: " · ")
    }
    /// They could belong to another recording.
    public var isDoubtful: Bool { (written ?? 0) >= 12 && Double(placed ?? 0) < Double(written ?? 0) * 0.35 }
    public static let doubt = "Few of these lyrics were found in the recording. Check that they belong to this song."
}

public struct LyricWord: Decodable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double
    public let timing_reliable: Bool?
    public let manual: Bool?
    public let manualUntimed: Bool?
    public let karaokeUnits: [KaraokeUnit]?
    public let occurrenceID: String?
    public let kind: String?
    public let timingStatus: String?
    public let presentation: String?
    /// What the recogniser heard in place of this written word.
    public let heard: String?
}

public struct KaraokeUnit: Decodable, Sendable {
    public let start: Double
    public let end: Double
    public let prefix: String
    public let active: String
    public let suffix: String
}

public struct WordFocus: Decodable, Sendable {
    public let index: Int
    public let text: String
    public let low: Double
    public let high: Double
    public let start: Double
    public let end: Double
    public let previous: String
    public let next: String
    public let leftAnchor: Int?
    public let rightAnchor: Int?
}

public struct TimingDraft: Equatable, Sendable {
    public static let minimum = 0.06
    public let low: Double
    public let high: Double
    public private(set) var start: Double
    public private(set) var end: Double

    public init(low: Double, high: Double, start: Double, end: Double) {
        self.low = low
        self.high = max(low, high)
        let minimum = min(Self.minimum, self.high - low)
        self.start = min(self.high - minimum, max(low, start))
        self.end = min(self.high, max(self.start + minimum, end))
    }

    public init(_ focus: WordFocus) {
        self.init(low: focus.low, high: focus.high, start: focus.start, end: focus.end)
    }

    public var canSave: Bool { high - low + 1e-8 >= Self.minimum }

    public mutating func moveStart(to time: Double) {
        guard canSave else { return }
        start = min(max(low, end - Self.minimum), max(low, time))
    }

    public mutating func moveWord(to proposedStart: Double) {
        guard canSave else { return }
        let length = end - start
        start = max(low, min(high - length, proposedStart))
        end = min(high, start + length)
    }

    public mutating func moveEnd(to time: Double) {
        guard canSave else { return }
        end = min(high, max(start + Self.minimum, time))
    }
}

public struct Track: Decodable, Sendable {
    public struct Pilot: Decodable, Sendable {
        public let status: String
        public let mode: String?
        public let detail: String?
        public let observations: Int?
        public let protectedProjection: Bool?
        public let method: String?
    }

    public let words: [LyricWord]
    public let acousticPilot: Pilot?
    public let sourceWords: [LyricWord]?
    public let karaokeMode: String?
    public let generatedTimeline: Bool?
    public let rawTranscript: String?
    public let analysisReport: String?
    public let canCompareSource: Bool?
    public let timingSource: String?
    public let lines: [[Int]]
    public let focus: WordFocus?
    public let pendingWord: Int?
    public let canEditWords: Bool?
    public let summary: RenderSummary
    public let vocalPreview: Bool
    public let vocalSource: String?
    public let settings: StudioSettings
    public let activeSize: Double
    public let inactiveSize: Double
    public let gap: Double
    public let baseline: Double
    public let equaliserColours: [String]
    public let lyricWindows: [[Double]]
    public var visuals: VisualAnalysis?
}

public struct VisualAnalysis: Decodable, Sendable {
    public let wave: [Double]
    public let waveRate: Double
    public let vocalWave: [Double]?
    public let bands: [[Double]]
    public let bandRate: Double
    public let frequencies: [Double]
    public let vocalBands: [Int]?
    public let energy: [Double]
    public let energyRate: Double
    public let beats: [Double]
}

public struct Statistics: Decodable, Sendable {
    public struct Look: Decodable, Identifiable, Sendable {
        public let id: String
        public let settings: StudioSettings
        public let count: Int
    }

    public struct Effect: Decodable, Identifiable, Sendable {
        public let key: String
        public let count: Int
        public var id: String { key }
    }

    public struct Preset: Decodable, Identifiable, Sendable {
        public let name: String
        public let settings: StudioSettings
        public var id: String { name }
    }

    public let total: Int
    public let popular: [Look]
    public let choices: [Effect]
    public let effects: [Effect]
    public let presets: [Preset]
}

public func parseStudioTime(_ input: String) -> Double? {
    let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count),
          let time = Double(parts.last ?? ""), time.isFinite, time >= 0 else { return nil }
    if parts.count == 1 { return time }
    guard let minutes = Int(parts[0]), minutes >= 0, time < 60 else { return nil }
    return Double(minutes) * 60 + time
}
