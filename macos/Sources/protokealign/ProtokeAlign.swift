import Foundation
import ProtokeAcoustics
import ProtokePhonetics

@main
struct ProtokeAlign {
    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            log(error.localizedDescription)
            exit(1)
        }
    }

    private static let usage = """
    protokealign lyrics --lyrics FILE [--language en-us] [--espeak EXECUTABLE] [--overrides FILE]
    protokealign align --lyrics FILE (--evidence FILE | --audio FILE --model FILE --manifest FILE)
                       [--stem FILE] [--stem-offset SECONDS] [--cache DIRECTORY] [--compute cpu|all]
                       [--language CODE] [--espeak EXECUTABLE] [--overrides FILE]
                       [--anchors FILE] [--locks FILE] [--output FILE]
                       [--mode performance|regional|repetitions|hybrid] [--transcript FILE] [--waveform FILE]
                       [--displacement legacy|graded] [--repeat-search legacy|transcript|acoustic] [--missing-suggestions yes]
    protokealign infer --audio FILE --model FILE (--manifest FILE | --onnx-vocab FILE) --output FILE
                       [--stem FILE] [--stem-offset SECONDS] [--cache DIRECTORY] [--compute cpu|all]
                       [--onnx-graph optimized|reference]
    protokealign digest --model FILE
    protokealign runtime
    protokealign recognise --project FILE --audio FILE --model FILE --onnx-vocab FILE --espeak FILE --output FILE
                            [--stem FILE] [--cache DIRECTORY]
    protokealign sounds --audio FILE [--stem FILE] --words FILE --sounds-model FILE --model FILE --onnx-vocab FILE
                         --espeak FILE [--language CODE] [--cache DIRECTORY] --output FILE     (macOS, experimental)
    protokealign features --audio FILE [--stem FILE] [--start SECONDS] [--duration SECONDS] [--output FILE]
    protokealign refine --report FILE --audio FILE [--stem FILE] [--stem-offset SECONDS]
                        [--policy legacy|onset|offset|selective|adaptive|articulation] --output FILE
    protokealign enhance --report FILE [--baseline FILE] [--spectral yes|no] [--duration-evidence yes|no]
                         [--waveform FILE] --output FILE
    protokealign score --report FILE --reference FILE [--baseline FILE] [--level phone|syllable|word]
    """

    private static func run(_ arguments: [String]) async throws {
        guard let command = arguments.first, command != "--help" else { print(usage + "\n" + PerformCommand.usage + "\n" + ArtworkCommand.usage); return }
        if try await PerformCommand.handle(arguments) { return }
        if try ArtworkCommand.handle(arguments) { return }
        if command == "runtime", arguments.count == 1 {
            print(String(decoding: try JSONEncoder().encode(MusicLyricsModel.runtimeStatus()), as: UTF8.self))
            return
        }
        if command == "ipa-runtime", arguments.count == 1 {
            print(NativeONNXPhonemeModel.isAvailable ? "available" : "unavailable")
            return
        }
        if command == "music-runtime", arguments.count == 1 {
            print(MusicLyricsModel.isAvailable ? "available" : "unavailable")
            return
        }
        let inferenceOptions = ["audio", "model", "manifest", "stem", "stem-offset", "cache", "compute", "onnx-vocab", "onnx-graph"]
        var values = (command == "lyrics" || command == "align") ? ["lyrics", "language", "espeak", "overrides"] : []
        switch command {
        case "lyrics": break
        case "align": values += inferenceOptions + ["evidence", "anchors", "locks", "output", "mode", "transcript", "waveform",
                                                     "displacement", "repeat-search", "missing-suggestions"]
        case "infer": values = inferenceOptions + ["output"]
        case "recognise": values = inferenceOptions + ["project", "espeak", "output"]
        case "sounds": values = inferenceOptions + ["words", "sounds-model", "espeak", "language", "output"]
        case "digest": values = ["model"]
        case "features": values = ["audio", "stem", "start", "duration", "output"]
        case "refine": values = ["report", "audio", "stem", "stem-offset", "policy", "output"]
        case "enhance": values = ["report", "baseline", "spectral", "duration-evidence", "waveform", "output"]
        case "score": values = ["report", "reference", "baseline", "level"]
        default: throw PhoneticError.invalid(usage)
        }
        let options = try Options(Array(arguments.dropFirst()), allowed: Set(values))
        if command == "recognise" {
            let request = try decode(ProjectRecognition.self, options.required("project"))
            log("stage:articulation")
            let result = try await infer(options) { fraction in
                log("progress:\(fraction)")
            }
            let input = AcousticInput(audio: try options.required("audio"), vocalStem: options.url("stem"))
            let report = try request.run(inference: result, input: input, espeak: options.required("espeak")) {
                log("stage:\($0)")
            }
            try write(report, to: options.required("output"))
            return
        }
        #if canImport(Accelerate)
        if command == "sounds" {
            let file = try options.required("sounds-model"), sounds = try WordSounds(model: file)
            guard options["stem-offset"] == nil else { throw PhoneticError.invalid("The stem must start with the song.") }
            log("stage:articulation")
            let heard = try await infer(options) { log("progress:\($0)") }
            log("stage:sounds")
            let input = AcousticInput(audio: try options.required("audio"), vocalStem: options.url("stem"))
            try write(sounds.analyse(input, wordFile: options.required("words"), language: options["language"] ?? "en-us",
                                     espeak: options.required("espeak"), model: file, phonemes: heard.evidence), to: options.required("output"))
            return
        }
        #else
        if command == "sounds" { throw PhoneticError.invalid("Sound timing inside words needs macOS.") }
        #endif
        if command == "infer" {
            let output = try options.required("output")
            let result = try await infer(options)
            try write(result.evidence, to: output)
            return
        }
        if command == "digest" {
            print(try CoreMLPhonemeModel.modelDigest(options.required("model")))
            return
        }
        if command == "features" {
            guard let start = Double(options["start"] ?? "0"), let duration = Double(options["duration"] ?? "5") else {
                throw PhoneticError.invalid("Spectrogram start and duration must be in seconds.")
            }
            let input = try AcousticInput(audio: options.required("audio"), vocalStem: options.url("stem"))
            try write(Spectrogram.analyse(input, start: start, duration: duration), to: options.url("output"))
            return
        }
        if command == "refine" {
            guard let offset = Double(options["stem-offset"] ?? "0"), offset.isFinite,
                  options["stem-offset"] == nil || options["stem"] != nil,
                  let policy = BoundaryRefiner.Policy(rawValue: options["policy"] ?? "legacy") else {
                throw PhoneticError.invalid("Supply a finite offset for the isolated stem.")
            }
            let source = try PhoneticAlignment.read(Data(contentsOf: options.required("report")))
            let input = try AcousticInput(audio: options.required("audio"), vocalStem: options.url("stem"), stemOffsetSeconds: offset)
            try write(Spectrogram.refine(source, with: input, policy: policy), to: options.required("output"))
            return
        }
        if command == "score" {
            let report = try PhoneticAlignment.read(Data(contentsOf: options.required("report")))
            let reference = try decode([String: SampleSpan].self, options.required("reference"))
            let baseline = try options.url("baseline").map { try decode([String: SampleSpan].self, $0) }
            guard let level = BoundaryBenchmark.Level(rawValue: options["level"] ?? "phone") else {
                throw PhoneticError.invalid("Choose phone, syllable or word for --level.")
            }
            try write(BoundaryBenchmark.compare(report, reference: reference, baseline: baseline, level: level))
            return
        }
        if command == "enhance" {
            let report = try PhoneticAlignment.read(Data(contentsOf: options.required("report")))
            let baseline = try options.url("baseline").map { try decode([String: BaselineWordTiming].self, $0) } ?? [:]
            let spectral = options["spectral"] ?? "yes"
            let duration = options["duration-evidence"] ?? "yes"
            guard ["yes", "no"].contains(spectral), ["yes", "no"].contains(duration) else {
                throw PhoneticError.invalid("Choose yes or no for spectral and duration evidence.")
            }
            let waveform = try options.url("waveform").map { try RepetitionAudio.prepare(AcousticInput(audio: $0)) }
            try write(TimingEnhancer().enhance(report, baseline: baseline, spectral: spectral == "yes",
                                               durationEvidence: duration == "yes", waveform: waveform), to: options.required("output"))
            return
        }
        let clock = ContinuousClock()
        let start = clock.now
        let text = try String(contentsOf: options.required("lyrics"), encoding: .utf8)
        let lyrics = LyricSource(text)
        var pronunciation = [PronouncedWord]()
        let overrides = try options.url("overrides").map { try decode([String: PronunciationOverride].self, $0) } ?? [:]
        let phonemizer = options.url("espeak").map(ESpeakPhonemizer.init(executable:))
        if phonemizer != nil || !overrides.isEmpty || command == "lyrics" {
            pronunciation = try preparePronunciations(for: lyrics, language: options["language"] ?? "en-us",
                                                       overrides: overrides, using: phonemizer)
        }
        if command == "lyrics" {
            try write(LyricPlan(source: lyrics, pronunciations: pronunciation))
            return
        }
        guard pronunciation.contains(where: { !$0.variants.isEmpty }) else {
            throw PhoneticError.invalid("Supply --espeak or pronunciation --overrides for these lyrics.")
        }
        let evidence: AcousticEvidence
        var evidenceKey: String?
        if let source = options.url("evidence") {
            guard inferenceOptions.allSatisfy({ options[$0] == nil }) else {
                throw PhoneticError.invalid("Choose either --evidence or local Core ML inference.")
            }
            evidence = try decode(AcousticEvidence.self, source)
        } else {
            let inference = try await infer(options)
            evidence = inference.evidence
            evidenceKey = inference.cacheKey
        }
        let anchors = try options.url("anchors").map { try decode([String: TimingAnchor].self, $0) } ?? [:]
        let locks = try options.url("locks").map { try decode([String: SampleSpan].self, $0) } ?? [:]
        let alignmentStart = clock.now
        let report: PhoneticAlignment
        if let name = options["mode"] {
            guard let mode = PerformanceReconstruction.Mode(rawValue: name) else {
                throw PhoneticError.invalid("Choose performance, regional, repetitions or hybrid for --mode.")
            }
            let displacement = options["displacement"] ?? "legacy"
            let suggestions = options["missing-suggestions"] ?? "no"
            guard ["legacy", "graded"].contains(displacement),
                  ["yes", "no"].contains(suggestions),
                  let repeatSearch = PerformanceAligner.RepeatSearch(rawValue: options["repeat-search"] ?? "legacy") else {
                throw PhoneticError.invalid("Choose legacy or graded displacement and legacy, transcript or acoustic repeat search.")
            }
            let transcript = try options.url("transcript").map { try decode([ObservedTranscriptWord].self, $0) } ?? []
            let audio = options.url("waveform").map { AcousticInput(audio: $0) }
                ?? options.url("audio").map {
                    AcousticInput(audio: $0, vocalStem: options.url("stem"), stemOffsetSeconds: Double(options["stem-offset"] ?? "0") ?? 0)
                }
            let waveform = mode.useRepetitions ? try audio.map(RepetitionAudio.prepare) : nil
            report = try PerformanceAligner().align(lyrics: lyrics, pronunciations: pronunciation, evidence: evidence,
                                                     anchors: anchors, locks: locks, transcript: transcript, phonemizer: phonemizer,
                                                     waveform: waveform, evidenceKey: evidenceKey, mode: mode,
                                                     improvedDisplacement: displacement == "graded", repeatSearch: repeatSearch,
                                                     missingSuggestions: suggestions == "yes")
            if let result = report.performance {
                log("Performance: \(result.candidateWords) candidates · \(result.acceptedWords) accepted · \(result.events.count) occurrences")
            }
        } else {
            guard options["transcript"] == nil, options["waveform"] == nil else {
                throw PhoneticError.invalid("Supply a performance --mode to use a transcript or repetition waveform.")
            }
            report = try SequenceAligner().align(lyrics: lyrics, pronunciations: pronunciation, evidence: evidence,
                                                 anchors: anchors, locks: locks, evidenceKey: evidenceKey)
        }
        try write(report, to: options.url("output"))
        let summary = report.summary
        log("\(summary.alignedWords)/\(summary.processedWords) words, \(summary.alignedSyllables) syllables, "
            + "\(summary.alignedPhones) phones, \(summary.unassignedEvents) unassigned events, "
            + "\(summary.relocatedWords) relocations, \(summary.reviewWords) words to review")
        log("Reconciliation and report \(alignmentStart.duration(to: clock.now)) · total \(start.duration(to: clock.now))")
    }

    private static func infer(_ options: Options,
                              progress: @Sendable @escaping (Double) -> Void = { _ in }) async throws -> InferenceResult {
        guard let offset = Double(options["stem-offset"] ?? "0"), offset.isFinite,
              let compute = CoreMLPhonemeModel.Compute(rawValue: options["compute"] ?? "cpu"),
              options["stem-offset"] == nil || options["stem"] != nil else {
            throw PhoneticError.invalid("Choose a finite stem offset and cpu or all for --compute.")
        }
        let model: any AcousticInference
        if let vocabulary = options.url("onnx-vocab") {
            guard options["manifest"] == nil, compute == .cpu,
                  let graph = NativeONNXPhonemeModel.Graph(rawValue: options["onnx-graph"] ?? "optimized") else {
                throw PhoneticError.invalid("Use --onnx-vocab for a native ONNX CPU model.")
            }
            model = try NativeONNXPhonemeModel(model: options.required("model"), vocabulary: vocabulary, cache: options.url("cache"), graph: graph)
        } else {
            guard options["onnx-graph"] == nil else { throw PhoneticError.invalid("Graph settings require ONNX inference.") }
            let manifest = try CoreMLPhonemeManifest.read(from: options.required("manifest"))
            model = try CoreMLPhonemeModel(model: options.required("model"), manifest: manifest,
                                          compute: compute, cache: options.url("cache"))
        }
        let audio = try AcousticInput(audio: options.required("audio"), vocalStem: options.url("stem"), stemOffsetSeconds: offset)
        let start = ContinuousClock.now
        let result = try await model.infer(audio, progress: progress)
        let elapsed = start.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        log("Acoustic stage \(String(format: "%.1f", seconds)) s · cache \(result.cacheHit ? "hit" : "miss")")
        return result
    }

    private struct LyricPlan: Encodable {
        let source: LyricSource
        let pronunciations: [PronouncedWord]
    }

    private struct Options {
        let values: [String: String]

        init(_ arguments: [String], allowed: Set<String>) throws {
            var values = [String: String]()
            var iterator = arguments.makeIterator()
            while let flag = iterator.next() {
                let key = String(flag.dropFirst(2))
                guard flag.hasPrefix("--"), allowed.contains(key), values[key] == nil,
                      let value = iterator.next(), !value.isEmpty, !value.hasPrefix("--") else {
                    throw PhoneticError.invalid("Invalid or repeated option \(flag). Use --help for usage.")
                }
                values[key] = value
            }
            self.values = values
        }

        subscript(_ name: String) -> String? { values[name] }
        func url(_ name: String) -> URL? { values[name].map { URL(fileURLWithPath: $0) } }
        func required(_ name: String) throws -> URL {
            guard let value = url(name) else { throw PhoneticError.invalid("Supply --\(name).") }
            return value
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private static func write<T: Encodable>(_ value: T, to output: URL? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(value)
        data.append(10)
        if let output {
            // Publish a complete file and fail if the destination already exists.
            let temp = output.deletingLastPathComponent().appendingPathComponent(".protoke-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: temp) }
            try data.write(to: temp, options: .withoutOverwriting)
            try FileManager.default.linkItem(at: temp, to: output)
        } else {
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    private static func log(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}
