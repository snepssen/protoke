import Foundation
import ProtokeAcoustics
import ProtokePerformance

/// `perform`: the production acoustic pass behind Recognise Lyrics.
///   master (+ optional vocal source) + ASR words (+ optional written lyrics)
///   → music-model posteriors (cached) → M3 fusion → passage arbitration → repetition groups
///   → channels → activity (domain switch) → events and unexplained spans → Timeline V2.
/// `frontend-check` compares the native feature extractor with the publisher's golden data.
/// `channels` writes the channels alone (research fitting and diagnostics).
enum PerformCommand {
    static let usage = """
    protokealign perform --audio FILE --transcript FILE --model-dir DIRECTORY --output FILE
                         [--stem FILE] [--lyrics FILE] [--cache DIRECTORY] [--detector FILE] [--memory standard|low|auto]
    protokealign frontend-check --golden FILE
    protokealign channels --audio FILE [--stem FILE] [--model-dir DIRECTORY] [--cache DIRECTORY] [--memory standard|low|auto] --output FILE
    """

    static func handle(_ arguments: [String]) async throws -> Bool {
        guard let command = arguments.first, ["perform", "frontend-check", "channels"].contains(command) else { return false }
        var options = [String: String]()
        var i = 1
        while i < arguments.count {
            guard arguments[i].hasPrefix("--"), i + 1 < arguments.count else { throw PerformanceError.audio(usage) }
            options[String(arguments[i].dropFirst(2))] = arguments[i + 1]
            i += 2
        }
        func url(_ key: String) -> URL? { options[key].map { URL(fileURLWithPath: $0) } }
        func required(_ key: String) throws -> URL {
            guard let value = url(key) else { throw PerformanceError.audio("Missing --\(key).\n\(usage)") }
            return value
        }
        switch command {
        case "frontend-check": try frontendCheck(required("golden"))
        case "channels":
            let (channels, master16) = try ChannelAnalyser.analyse(master: required("audio"), vocal: url("stem"))
            var c = channels
            if let directory = url("model-dir") {
                let memory = options["memory"] ?? "auto"
                let model = MusicLyricsModel(directory: directory, cache: url("cache"),
                                             lowMemory: memory == "low" || (memory == "auto" && MusicLyricsModel.lowMemoryByDefault))
                let (posteriors, _) = try model.posteriors(samples: master16, identity: try identity(required("audio"))) { _ in }
                c.nonBlank = nonBlank(posteriors, channels: c)
            }
            try write(c, to: required("output"))
        default: try await perform(master: required("audio"), stem: url("stem"), transcript: required("transcript"),
                                   lyrics: url("lyrics"), modelDirectory: required("model-dir"), cache: url("cache"),
                                   detector: url("detector"), memory: options["memory"] ?? "auto", output: required("output"))
        }
        return true
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func identity(_ url: URL) throws -> String {
        try MusicLyricsModel.digest(url)
    }

    static func frontendCheck(_ golden: URL) throws {
        struct Golden: Decodable { let input: [Float]; let features: [[Float]] }
        let g = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: golden))
        let (features, _, frames) = SeamlessFrontend().features(g.input[...])
        var worst: Float = 0, total: Float = 0
        for t in 0..<min(frames, g.features.count) {
            for k in 0..<160 {
                let d = abs(features[t * 160 + k] - g.features[t][k])
                worst = max(worst, d)
                total += d
            }
        }
        let report = ["frames": Double(frames), "goldenFrames": Double(g.features.count),
                      "maxAbsDifference": Double(worst), "meanAbsDifference": Double(total) / Double(max(1, frames * 160))]
        print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), encoding: .utf8)!)
    }

    static func nonBlank(_ p: CharacterPosteriors, channels c: PerformanceChannels) -> [Float] {
        (0..<c.count).map { i in
            let t = c.time(i)
            let frame = max(0, min(p.frames - 1, Int((t - p.origin) / p.hop)))
            return 1 - exp(p.background(frame))
        }
    }

    static func lyricWords(_ url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var words = [String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("[") || trimmed.hasPrefix("#") { continue }
            for match in trimmed.matches(of: /[\w'’-]+/) {
                let word = String(match.output)
                if word.contains(where: { $0.isLetter || $0.isNumber }) { words.append(word) }
            }
        }
        return words
    }

    static func perform(master: URL, stem: URL?, transcript: URL, lyrics: URL?, modelDirectory: URL, cache: URL?,
                        detector: URL?, memory: String, output: URL) async throws {
        var cost = [String: Double]()
        func timed<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
            let start = Date()
            defer { cost[key] = (Date().timeIntervalSince(start) * 100).rounded() / 100 }
            return try body()
        }
        log("stage:analysis")
        let (analysed, master16) = try timed("channels_s") { try ChannelAnalyser.analyse(master: master, vocal: stem) }
        var channels = analysed
        log("stage:music")
        let low = memory == "low" || (memory == "auto" && MusicLyricsModel.lowMemoryByDefault)
        let model = MusicLyricsModel(directory: modelDirectory, cache: cache, lowMemory: low)
        let (posteriors, report) = try timed("music_s") {
            try model.posteriors(samples: master16, identity: try identity(master)) { log("progress:\($0)") }
        }
        cost["music_inference_s"] = (report.inferenceSeconds * 100).rounded() / 100
        cost["music_frontend_s"] = (report.featureSeconds * 100).rounded() / 100
        cost["music_cache_hit"] = report.cacheHit ? 1 : 0
        channels.nonBlank = nonBlank(posteriors, channels: channels)
        log("stage:fusion")
        struct ASRWord: Decodable { let text: String; let start: Double; let end: Double }
        let asr = try JSONDecoder().decode([ASRWord].self, from: Data(contentsOf: transcript)).map {
            TimedWord(text: $0.text, start: $0.start, end: $0.end, timing: .asr, source: stem == nil ? "master" : "vocals")
        }
        let written = try lyrics.map(lyricWords)
        let fusion = timed("fusion_s") { PerformanceFusion.fuse(asr: asr, posteriors: posteriors, lyrics: written?.isEmpty == false ? written : nil) }
        log("stage:events")
        let activityModel = try detector.map { try JSONDecoder().decode(ActivityDetector.self, from: Data(contentsOf: $0)) }
            ?? ActivityDetector.production
        let (active, probability, activity) = activityModel.detect(channels)
        let sampleRate = try ChannelAnalyser.sourceSampleRate(master)
        let (events, unexplained) = EventBuilder.events(channels: channels, active: active, probability: probability,
                                                        words: fusion.words, repetitions: fusion.repetitions,
                                                        sampleRate: sampleRate, source: stem == nil ? "master" : "vocals")
        var counts = fusion.counts
        counts["events"] = events.count
        counts["unexplainedSpans"] = unexplained.count
        let duration = Double(master16.count) / 16_000
        let timeline = PerformanceTimeline(
            schema: PerformanceTimeline.schema, sampleRate: sampleRate, duration: duration,
            provenance: ["music": "redbaty/ytm-lyrics-aligner \(MusicLyricsModel.revision) int8, master, \(Int(model.window)) s/\(Int(model.context)) s centre crop",
                         "fusion": "E5 int8 M3 + E8a passage arbitration (frozen)",
                         "channels": "10 ms hop; 25 ms Hann @ 32 kHz; YIN @ 16 kHz",
                         "activity": "\(activity.detector) (\(activity.domain)), \(activityModel.fitted)",
                         "classification": "heuristic, uncalibrated",
                         "source": stem == nil ? "master" : "vocal source"],
            channels: channels, words: fusion.words, events: events, repetitions: fusion.repetitions,
            passages: fusion.passages, unexplained: unexplained, activity: activity, counts: counts, cost: cost)
        try write(timeline, to: output)
        log("stage:done")
    }
}

