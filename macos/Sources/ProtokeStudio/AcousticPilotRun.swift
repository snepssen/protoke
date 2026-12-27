import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// Runs the qualified E24 pilot on a song (`acoustic_pilot.prepare_fresh`).
/// It is used only as it was qualified: this helper, these models, this
/// eSpeak NG and this kind of recording. Anything else keeps the ordinary
/// highlighting and says why.
enum AcousticPilotRun {
    /// The published words as the pilot is told about them. A recognised spelling is offered only when its match in time is unique.
    static func priors(_ words: [Word], recognised: [Word] = [], supplied: Bool = false) -> [PyDict] {
        let tokens = recognised.filter { $0["start"]?.finite != nil && $0["end"]?.finite != nil }.stablySorted { $0.start < $1.start }, starts = tokens.map(\.start)
        return words.stablySorted { $0.start < $1.start }.compactMap { word in
            guard let text = word["text"]?.string, !text.stripped.isEmpty, text.scalarCount <= 256, let a = word["start"]?.finite, let b = word["end"]?.finite, 0 <= a, a <= b else { return nil }
            let first = bisectLeft(starts, a - 0.12), last = max(first, bisectLeft(starts, b))
            let matching = tokens[first..<last].filter { token in
                token.flag("text") && pyMax(0, pyMin(token.end, b) - pyMax(token.start, a)) >= 0.65 * pyMax(pyMax(0.01, b - a), token.end - token.start)
            }
            let raw = supplied && matching.count == 1 ? matching.first!["text"]! : .none
            return PyDict([("text", .str(text)), ("start", word["start"]!), ("end", word["end"]!), ("recognised", raw), ("supplied", raw.truthy ? .str(text) : .none),
                           ("language", word["language"] ?? "en-US"),
                           ("locked", .bool(word.manual || word.flag("manualUntimed") || word["timing_reliable"].map { $0 != .bool(true) } ?? false))])
        }
    }

    private static func fallback(_ detail: String, _ reason: String? = nil) -> PyDict {
        PyDict([("status", "fallback"), ("detail", .str(detail))] + (reason.map { [("reason", .str($0))] } ?? []))
    }

    static func run(_ audio: String, voice: String?, folder: String, words: [Word], recognised: [Word], supplied: Bool, tools: PreparationTools,
                    stages: inout StageRecords) async throws -> (pilot: PyDict, projection: PyValue) {
        let absent = "Qualified E24 models or eSpeak NG are unavailable."
        func refused(_ state: String, _ why: String) -> (PyDict, PyValue) {
            stages.report("pilot", state, why + " Existing highlighting is used.")
            return (fallback(absent), .none)
        }
        guard let helper = tools.pilot, let espeak = tools.espeak else { return refused(StageStatus.runtimeAbsent, "This build has no acoustic pilot, or eSpeak NG is missing.") }
        let spectral = tools.pilotModels + "/e9-e10.json", ownership = tools.pilotModels + "/ownership.json"
        guard TrackDiscovery.isFile(spectral), TrackDiscovery.isFile(ownership) else { return refused(StageStatus.modelAbsent, "The acoustic pilot's models are not installed.") }
        let seal = AcousticQualification(helper: URL(fileURLWithPath: helper), models: URL(fileURLWithPath: tools.pilotModels), espeak: URL(fileURLWithPath: espeak))
        guard case .qualified(let identities, let profiles) = seal.check() else {
            return refused(StageStatus.qualification, "The acoustic pilot's program or models are not the qualified ones.")
        }
        do {
            let offered = priors(words, recognised: recognised, supplied: supplied), payload = PyValue.list(offered.map(PyValue.dict)).dumpedCompact()
            let request = folder + "/native-word-priors.json", target = folder + "/" + PreparedSong.ownership
            try payload.write(to: URL(fileURLWithPath: request))
            var arguments = [audio, target, "--weights", spectral, "--ownership", ownership, "--words", request, "--espeak", espeak]
            if let decision = seal.decision { arguments += ["--decision", decision.path] }
            if let voice, ProjectManifest.realPath(voice) != ProjectManifest.realPath(audio) { arguments += ["--voice", voice] }
            _ = try await HelperProcess(URL(fileURLWithPath: helper), arguments, environment: tools.environment, timeout: 180).run()
            let result = readTable(target), evidence = result["analysis"], sum = PyValue.str(try FileIdentity.known(audio))
            guard var projection = result["projection"]?.dictValue, let rate = projection["masterRate"], let clock = rate.number, let found = projection["words"]?.listValue,
                  evidence?["audioIdentity"] == sum, evidence?["schema"] == "protoke.e23.native-spectral/1", projection["schema"]?.string == AcousticQualification.projection,
                  projection["source"] == "fresh-native", result["cacheHit"] == .bool(false), projection["policy"]?.string == AcousticQualification.policy, projection["audioSHA256"] == sum,
                  projection["weightsSHA256"]?.string == identities["ownership"], projection["spectralWeightsSHA256"]?.string == identities["spectral"], projection["decisionSHA256"]?.string == identities["decision"],
                  evidence?["laneIdentity"]?.string == (try FileIdentity.known(voice ?? audio)), projection["wordInputSHA256"]?.string == FileIdentity.sha256(of: payload),
                  evidence?["rate"] == rate, let samples = projection["masterSamples"], evidence?["sampleCount"] == samples,
                  let lane = evidence?["lane"], let input = projection["inputRate"], let occurrences = projection["occurrenceCount"] else {
                throw PreparedState.Unsupported("The native ownership projection does not match the track and prior.")
            }
            let profile = PyValue.dict(PyDict([("rate", rate), ("inputRate", input), ("lane", lane)]))
            guard try profiles.contains(where: { try PyValue($0).equals(profile) }) else {
                stages.report("pilot", StageStatus.qualification, "The pilot is not qualified for this kind of recording. Existing highlighting is used.", [("profile", profile)])
                return (fallback("This audio profile has no E24 timing qualification."), .none)
            }
            struct Place: Hashable { let text: [UInt8], start, end: Int }
            let locks = Set(offered.filter { $0.flag("locked") }.map { Place(text: Array($0.text.utf8), start: pyRoundInt($0.start * clock), end: pyRoundInt($0.end * clock)) })
            let open = found.filter { word in
                guard let text = word["text"]?.string, let start = word["startSample"]?.integer, let end = word["endSample"]?.integer else { return true }
                return !locks.contains(Place(text: Array(text.utf8), start: start, end: end))
            }
            projection["words"] = .list(open)
            stages.report("pilot", StageStatus.succeeded, open.isEmpty ? "No word had enough evidence to divide." : "",
                          [("model", .str(identities["ownership"]!)), ("runtime", .str(identities["helper"]!)), ("words", .int(offered.count)), ("wordsWithSounds", .int(open.count)),
                           ("events", occurrences), ("profile", profile)])
            return (PyDict([("status", "ready"), ("mode", "adaptive"), ("source", lane), ("cached", false), ("observations", occurrences), ("researchModel", true),
                            ("protectedProjection", .bool(!open.isEmpty)), ("freshOwnership", true)]), .dict(projection))
        } catch where !Task.isCancelled {
            stages.report("pilot", StageStatus.failed, "The pilot stopped before it finished. Existing highlighting is used.")
            return (fallback("Native ownership was unavailable. Existing lyric timing remains active.", String(describing: type(of: error))), .none)
        }
    }
}
