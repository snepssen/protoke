import Foundation
import ProtokeDirector
import ProtokeProject

/// Experimental timing of sounds and syllables inside words (`protokealign sounds`, research/e47).
/// It runs only when asked for. Word edges, text and words the person corrected or locked stay as they are,
/// and whatever goes wrong leaves the ordinary highlighting.
enum WordSoundsRun {
    /// The complete record, beside the prepared song: what was measured, how it was read, and what is shown.
    static let record = "word-sounds.json"
    static let method = "word-sounds"
    static let model = ModelCatalogue.wordSounds.files[0].sha256

    /// The words as the engine is asked about them. One without sounds keeps its place in the song and stays whole.
    static func asked(_ words: [PyDict]) -> (words: [PyDict], notEnglish: Int) {
        let english = SpokenLanguage.english(words.map { $0.text("text") })
        let whole = zip(words, english).map { word, likely in !likely || !(word.text("language").lowercased().hasPrefix("en")) }
        return (zip(words, whole).map { $1 ? $0.with(("sounds", .list([]))) : $0 }, whole.count { $0 })
    }

    static func run(_ audio: String, voice: String?, folder: String, words: [Word], tools: PreparationTools, cache: String,
                    stages: inout StageRecords, advance: @escaping Advance) async throws -> (pilot: PyDict, projection: PyValue) {
        func refused(_ state: String, _ why: String) -> (PyDict, PyValue) {
            stages.report("sounds", state, why + " Existing highlighting is used.")
            return (PyDict([("status", "fallback"), ("method", .str(method)), ("detail", .str(why + " Existing highlighting is used."))]), .none)
        }
        guard let tool = tools.aligner, let espeak = tools.espeak else { return refused(StageStatus.runtimeAbsent, "This build cannot time sounds, or eSpeak NG is missing.") }
        guard let file = tools.wordSounds, TrackDiscovery.isFile(file) else { return refused(StageStatus.modelAbsent, "The model for sound timing is not installed.") }
        guard tools.phonemes.state == StageStatus.ready else { return refused(tools.phonemes.state, "Sound timing needs the phoneme model from Settings.") }
        guard try FileIdentity.known(file) == model else { return refused(StageStatus.modelIncompatible, "The model for sound timing is not the expected one.") }
        let (offered, foreign) = asked(AcousticPilotRun.priors(words))
        guard !offered.isEmpty else { return refused(StageStatus.notNeeded, "There are no timed words to look inside.") }
        do {
            let payload = PyValue.list(offered.map(PyValue.dict)).dumpedCompact(), request = folder + "/word-sounds-words.json", target = folder + "/" + record
            defer { try? FileManager.default.removeItem(atPath: request) }
            try payload.write(to: URL(fileURLWithPath: request))
            try? FileManager.default.removeItem(atPath: target)
            var command = [tool, "sounds", "--audio", audio, "--words", request, "--sounds-model", file, "--model", tools.phonemes.folder + "/onnx/model_quantized.onnx",
                           "--onnx-vocab", tools.phonemes.folder + "/vocab.json", "--espeak", espeak, "--cache", cache + "/recognition/posteriors", "--output", target]
            let isStem = voice.map { ProjectManifest.realPath($0) != ProjectManifest.realPath(audio) } ?? false
            if isStem { command += ["--stem", voice!] }
            let ended = try await LineTool(command, environment: tools.environment).run { line in
                if line.hasPrefix("progress:"), let done = Double(line.dropFirst(9)) { advance("wordSounds", 0.97 + 0.02 * max(0, min(1, done))) }
            }
            guard ended.status == 0 else { throw PreparedState.Unsupported("The sound timing helper stopped.") }
            let result = readTable(target, limit: 256_000_000), rows = result["words"]?.listValue ?? []
            guard result["schema"] == "protoke.word-sounds/4", rows.count == offered.count, let projection = result["projection"]?.dictValue, projection["masterRate"]?.integer != nil,
                  let divided = projection["words"]?.listValue, projection["audioSHA256"]?.string == (try FileIdentity.known(audio)),
                  projection["laneSHA256"]?.string == (try FileIdentity.known(isStem ? voice! : audio)), projection["modelSHA256"]?.string == model,
                  projection["wordInputSHA256"]?.string == FileIdentity.sha256(of: payload) else {
                throw PreparedState.Unsupported("The sound timing does not match the song and its words.")
            }
            let cuts = divided.reduce(0) { $0 + max(0, ($1["presentation"]?["sound"]?.listValue?.count ?? 1) - 1) }
            let whole = foreign == 0 ? "" : foreign == 1 ? "1 word that may not be English stays whole." : "\(foreign) words that may not be English stay whole."
            stages.report("sounds", StageStatus.succeeded, [divided.isEmpty ? "No word had enough evidence to divide." : "", whole].filter { !$0.isEmpty }.joined(separator: " "),
                          [("model", .str(model)), ("runtime", tools.alignerRuntime.map(PyValue.str) ?? .none), ("words", .int(rows.count)), ("wordsWithSounds", .int(divided.count)),
                           ("events", .int(cuts)), ("notEnglish", .int(foreign)), ("unnamedVoice", .int(result["unnamed"]?.listValue?.count ?? 0))])
            return (PyDict([("status", "ready"), ("mode", "adaptive"), ("source", isStem ? "lead" : "mix"), ("cached", false), ("observations", .int(cuts)), ("researchModel", true),
                            ("protectedProjection", .bool(!divided.isEmpty)), ("method", .str(method))]), .dict(projection))
        } catch where !Task.isCancelled {
            stages.report("sounds", StageStatus.failed, "Sound timing stopped before it finished. Existing highlighting is used.")
            return (PyDict([("status", "fallback"), ("method", .str(method)), ("detail", "Sound timing was unavailable. Existing lyric timing remains active.")]), .none)
        }
    }
}
