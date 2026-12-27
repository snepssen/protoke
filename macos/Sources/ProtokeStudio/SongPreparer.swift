import Foundation
import ProtokeAudio
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// Prepares one song from its recording (`app.prepare_item`,
/// `app.prepare_studio_track`): finds or recognises its words, measures the
/// voice and the music, and writes what it found as a prepared-song document.
/// The queue opens that document like any other, so a new song and a saved
/// one are the same thing afterwards.
///
/// A step that cannot run is named in the stage records, and the song goes on
/// without it. Timing made by hand is never moved.
struct SongPreparer: Sendable {
    /// What the queue needs to open the song.
    struct Prepared: @unchecked Sendable {
        let document: String, mix: String
        let evidence: MusicEvidence?
        /// What was done here, for the list of who did what.
        let work: [String]
        /// The speech recogniser that heard the words, when one ran.
        let recogniser: String?
    }

    let item: SongOpener.Item, request: PyDict, context: StudioContext, tools: PreparationTools, folder: String
    /// The songs of a shared lyric sheet.
    let sheets: [LyricSheet]
    let log: @Sendable (String) -> Void, advance: Advance

    private static let timingUsed = "The speech recogniser's own timing is used."

    func run() async throws -> Prepared {
        let audio = item.audio, project = item.project
        var settings = SongOpener.settings(item, request, defaults: context.defaults), stages = StageRecords(), work: [String] = []
        let lyricFree = settings.flag("lyricFree")
        advance("preparingAudio", 0)

        // The song's own files.
        var companions = TrackDiscovery.resolve(audio)
        if item.cleared.contains("cover") { companions.cover = nil }
        if item.cleared.contains("lyrics") { companions.lyrics = nil }
        if item.cleared.contains("vocals") || item.hasSuppliedStems { companions.vocals = nil }
        var found = try PyValue(companions.json).dictValue!
        let chosenCover = settings["cover"]?.ifTruthy?.string
        let isNeutral = chosenCover == nil && companions.cover == nil
        let cover = try chosenCover ?? companions.cover ?? SongOpener.neutralArtwork(folder)
        var sheet = sheets.isEmpty ? nil : LyricSheet.match(sheets, audio: audio)
        var lyrics = item.lyrics ?? (sheet == nil ? companions.lyrics : nil), pasted = item.lyricsText
        let paste = SavedPerformance.sidecar(audio, ".written-lyrics.json"), sum = PyValue.str(try FileIdentity.known(audio))
        if let text = item.lyricsText { try writeAtomically(PyValue.dict(PyDict([("audioSHA256", sum), ("text", .str(text))])).dumped(), toPath: paste) }
        else if item.lyrics == nil, case let written = readTable(paste), written["audioSHA256"] == sum { pasted = written["text"]?.string }
        if let text = pasted, !text.isEmpty { (sheet, lyrics) = (LyricSheet(title: "Pasted lyrics", lines: LyricSheet.lines(text)), nil) }
        else if let lyrics { sheet = try LyricSheet.track(lyrics) }
        let isPasted = !(pasted ?? "").isEmpty

        guard let duration = Self.seconds(audio, context.ffprobe), duration.isFinite, duration > 0 else { throw PreparedState.Unsupported("This song has no readable audio.") }
        try Task.checkCancellation()

        // What the music does, when the look follows it.
        var evidence: MusicEvidence?
        if Self.followsMusic(settings) {
            evidence = try await measure(settings, &work)
            work.append("Musical evidence")
        }
        try Task.checkCancellation()
        let voice = try await voice(settings, companions, evidence, duration, &stages, &work)
        found["vocals"] = voice.map(PyValue.str) ?? PyValue.none

        // The words.
        var transcript = lyricFree ? folder + "/lyric-free.json" : nil
        if let transcript {
            stages.report("recognition", StageStatus.disabled, "Lyrics are switched off for this song.")
            try Data("[]".utf8).write(to: URL(fileURLWithPath: transcript))
            sheet = nil
        } else {
            let reuse = settings["reuseJson"] != .bool(false)
            if reuse, let beside = transcriptBeside(duration) {
                log("Using existing transcript: \((beside as NSString).lastPathComponent)")
                stages.report("recognition", StageStatus.reused, "The transcript beside the song was used.")
                transcript = beside
            } else {
                let recogniser = Recogniser(tools: tools, cache: context.cache, ffmpeg: context.ffmpeg, audio: audio, voice: voice, command: settings.text("mwCmd"), log: log, advance: advance)
                do {
                    transcript = try await recogniser.words(chosen: settings["engine"]?.ifTruthy?.string ?? "auto", reuse: reuse, stages: &stages)
                    if stages.status("recognition") == StageStatus.succeeded { work.append("Recognition") }
                } catch let silence as Recogniser.NoTimedWords {
                    work.append("Recognition")
                    stages.report("recognition", StageStatus.fallback, "No timed words were found in this recording.")
                    if sheet != nil { log("No timed words from ASR. The lyric sheet is available for manual sync.") }
                    else {
                        try writeAtomically(Data("[]".utf8), toPath: silence.kept)
                        transcript = silence.kept
                        log("No timed words from ASR. Preparing a lyric-free video.")
                    }
                }
            }
        }
        advance("matching", 0.35)
        let recognised = transcript, heard = try transcript.map { try Transcript.load($0).words } ?? []
        var words = heard
        let written = sheet.map { LyricSheet.cleaned($0.lines) }

        // Music-aware timing, unless the song's timing was corrected or saved before.
        var refinement: PyDict?, keepsPerformance = false, acoustic: (timeline: PyDict, path: String)?
        let kept = lyricFree ? nil : try savedTiming(voice, heard, written, duration)
        let onlyEvents = kept != nil && (project == nil || SavedPerformance.hasEvidence(audio))
        if let kept { log(kept) }
        if let kept, !onlyEvents { stages.report("music", StageStatus.kept, kept) }
        else {
            let text = written?.joined(separator: "\n") ?? ""
            acoustic = try await MusicPass(tools: tools, cache: context.cache).run(audio, stem: voice, words: heard, lyrics: text, stages: &stages, advance: advance)
            if let acoustic {
                log("Acoustic performance: " + MusicPass.summary(acoustic.timeline))
                if let kept, onlyEvents { stages.explain("music") { "\($0) \(kept) Vocal events were still measured." } }
                else if !heard.isEmpty, case let fused = MusicPass.words(acoustic.timeline), !fused.isEmpty { refinement = try SavedPerformance.refinement(audio, heard, text, fused) }
            } else if !heard.isEmpty, !onlyEvents {
                // The analysis cannot run now. What it found for this song before stays.
                refinement = try SavedPerformance.refined(audio, heard, text)
                keepsPerformance = try refinement == nil && project != nil && (sheet == nil || isPasted || lyrics != nil)
                    && SavedPerformance.isAsSaved(audio, project!.inputs, transcript: recognised, lyrics: lyrics, pasted: isPasted)
                if refinement != nil || keepsPerformance {
                    stages.explain("music") { $0.replacingOccurrences(of: Self.timingUsed, with: "").stripped + " This song keeps the timing it was saved with." }
                }
            }
            if let refinement {
                words = (refinement["words"]?.listValue ?? []).compactMap(\.dictValue)
                transcript = folder + "/fused.json"
                try refinement["words"]!.dumped().write(to: URL(fileURLWithPath: transcript!))
            }
        }
        try Task.checkCancellation()

        // Written lyrics decide the spelling, the recording decides the time.
        var draft: TimingDraft?, source: String?
        let stem = PythonText.splitExtension(audio).stem
        if let sheet, let written {
            let aligned = LyricAlignment.align(words, to: written)
            source = lyrics.map { ($0 as NSString).lastPathComponent } ?? sheet.title
            log("Cleaned and aligned lyrics from '\(source!)': \(aligned.matched)/\(aligned.written) words timed, \(aligned.written - aligned.matched) shown without highlighting")
            transcript = stem + ".corrected.json"
            draft = try TimingDraft(path: stem + ".sync.json", lines: PerformedTiming.value(aligned.lines), duration: .float(duration))
        } else {
            log("WARNING: " + (sheets.isEmpty ? "no companion lyric file found — using raw transcription" : "no matching track title in the lyric sheet — using raw transcription"))
        }
        if chosenCover == nil, !isNeutral { log("Using companion artwork: \((cover as NSString).lastPathComponent)") }

        // The performance: what is highlighted, and when.
        var performance: PyDict?, performed: TimingDraft?, observation: TimingDraft?, timingSource: String?
        if !lyricFree {
            let baseline = try draft?.resolved().words ?? words, text = written?.joined(separator: "\n") ?? Self.phrases(words)
            let pass = PhonemePass(tools: tools, cache: context.cache, audio: audio, stem: voice, raw: words, lyrics: text, baseline: baseline, duration: .float(duration), written: written)
            var (generated, edits) = try await pass.run(portable: project != nil, keep: keepsPerformance, stages: &stages, log: log, advance: advance)
            var facts: [(String, PyValue)] = []
            if let refinement, project == nil || acoustic == nil { facts.append(("refined", .dict(refinement))) }
            if acoustic != nil, project == nil { facts.append(("evidence", true)) }
            try SavedPerformance.mark(audio, &generated, facts)
            performance = generated
            var isImported = false
            if draft != nil, let overlay = Presentation.overlay(for: audio, identity: { try? FileIdentity.known(audio) }) {
                isImported = Presentation.applying(overlay, to: baseline, duration: duration) != nil
            }
            let saved = readTable(SavedPerformance.sidecar(audio, ".karaoke.json")), preferences = saved["audioSHA256"] == sum ? saved : PyDict()
            if let mode = preferences["presentation"]?.string, SongOpener.modes.contains(mode) { settings["karaokePresentation"] = .str(mode) }
            if generated.flag("lines"), draft?.edits.order.isEmpty ?? true, !isImported {
                performed = try TimingDraft(path: edits, lines: generated["lines"]!, duration: .float(duration), earlier: generated["earlier"]?.dictValue)
                if WrittenWords.isDoubtful(generated["summary"]?["lyrics"]) { log("WARNING: Few words of the lyrics were found in this recording. Check that they belong to this song.") }
                observation = try PerformedTiming.observed(SavedPerformance.sidecar(audio, ".observation.sync.json"), raw: heard, duration: .float(duration))
                transcript = folder + "/performed.json"
                timingSource = preferences["source"]?.string == "observation" && observation != nil ? "observation" : "performance"
            }
        }
        try Task.checkCancellation()

        // Vocal events, linked once to the review, the scenes and the face.
        var structure: PyValue?, shared: PyDict?
        if let acoustic {
            if let evidence, settings.flag("director") { structure = try MusicStructure.analyse(evidence, timeline: acoustic.path, cache: context.cache + "/musical", ffmpeg: context.ffmpeg) }
            shared = SharedEvidence.project(acoustic.timeline, stem: voice, evidence: evidence, structure: structure)
            if shared != nil { log("Linked acoustic events to lyric review and visor.") }
        }

        // Sound for the timeline and for listening.
        advance("karaoke", 0.90)
        let samples = try SongAudio.samples(audio, ffmpeg: context.ffmpeg), mix = folder + "/mix.wav"
        try SongAudio.write(samples, to: mix)
        let active = timingSource == "observation" ? observation : timingSource != nil ? performed : draft
        let spectrum = settings.text("waveform", "off") != "off"
        var preview: String?, solo: [Int16]?, voiceWave = PyValue.none
        if active != nil || spectrum, let voice {
            do {
                solo = try SongAudio.samples(voice, ffmpeg: context.ffmpeg)
                try SongAudio.write(solo!, to: folder + "/vocals.wav")
                preview = folder + "/vocals.wav"
                voiceWave = SoundAnalysis.measure(solo!, voice: nil, spectrum: false, party: false, bpm: nil)["waveform"]!
            } catch { log("Vocal preview unavailable: \(error.localizedDescription)") }
        }
        advance("karaoke", 0.96)
        let analysis = SoundAnalysis.measure(samples, voice: preview == nil ? nil : solo, spectrum: spectrum, party: settings.text("visualMode") == "party", bpm: SongOpener.tempo(settings))
        let length = analysis["duration"]!.number!

        // The experimental pilot looks for sounds inside the published words.
        var pilot: PyDict?, projection = PyValue.none
        if request["experimentalAcousticPilot"] != .bool(true) { stages.report("pilot", StageStatus.disabled, "Switched off.") }
        else if lyricFree { stages.report("pilot", StageStatus.notNeeded, "Lyrics are switched off for this song.") }
        else {
            advance("acousticPilot", 0.97)
            let published = try active?.resolved().words ?? transcript.map { try Transcript.load($0).words } ?? []
            let raw = try source == nil ? [] : recognised.map { try Transcript.load($0).words } ?? []
            let answer = try await AcousticPilotRun.run(audio, voice: voice, folder: folder, words: published, recognised: raw, supplied: source != nil, tools: tools, stages: &stages)
            (pilot, projection) = (answer.pilot, answer.projection)
            log("Native acoustic pilot: \(answer.pilot.text("status")).")
        }
        // Another way to the same display, for whoever asks for it. The pilot's answer comes first.
        if request["experimentalWordSounds"] == .bool(true), pilot?["status"]?.string != "ready" {
            if lyricFree { stages.report("sounds", StageStatus.notNeeded, "Lyrics are switched off for this song.") }
            else {
                advance("wordSounds", 0.97)
                let published = try active?.resolved().words ?? transcript.map { try Transcript.load($0).words } ?? []
                let answer = try await WordSoundsRun.run(audio, voice: voice, folder: folder, words: published, tools: tools, cache: context.cache, stages: &stages, advance: advance)
                (pilot, projection) = (answer.pilot, answer.projection)
                log("Experimental sound timing: \(answer.pilot.text("status")).")
            }
        }
        let rows = stages.rows.filter { tools.pilot != nil || $0["stage"] != "pilot" }
        work += rows.filter { ["music", "phonemes", "pilot", "sounds"].contains($0["stage"]?.string) && $0["status"]?.string == StageStatus.succeeded }.map { _ in "Acoustic analysis" }
        log(PreparedState.stageSummary(rows))

        // The document, in the order `prepared_song.write` keeps.
        func path(_ value: String?) -> PyValue { value.map { .dict(PyDict([("$path", .str($0))])) } ?? .none }
        func timeline(_ draft: TimingDraft?, _ lines: PyValue?) -> PyValue {
            guard let draft, let lines else { return .none }
            return .dict(PyDict([("edits", path(draft.path)), ("lines", lines), ("duration", .float(draft === active ? pyMin(duration, length) : duration))] + (draft.earlier.map { [("earlier", .dict($0))] } ?? [])))
        }
        var saved = performance
        if performed != nil { saved?["lines"] = .dict(PyDict([("$same", "performance")])) }
        if let report = performance?["report"]?.string { saved?["report"] = path(report) }
        let output = settings["outputDir"]?.ifTruthy?.string ?? (audio as NSString).deletingLastPathComponent
        let ownership = pilot != nil && TrackDiscovery.isFile(folder + "/" + PreparedSong.ownership) ? PyValue.dict(PyDict([("$file", .str(PreparedSong.ownership))])) : .none
        let timed = projection.truthy && pilot?["method"]?.string == WordSoundsRun.method ? [("sounds", PyValue.dict(PyDict([("$file", .str(WordSoundsRun.record))])))] : []
        let stems = project?.stems ?? []
        let document = PyDict([
            ("schema", .str(PreparedSong.schema)),
            ("song", .dict(PyDict([("name", .str(PythonText.splitExtension((audio as NSString).lastPathComponent).stem)), ("duration", .float(length)),
                                   ("colourSeed", .int(Int(UInt32.random(in: .min ... .max)))), ("lyricSource", source.map(PyValue.str) ?? .none)]))),
            ("media", .dict(PyDict([
                ("master", path(audio)), ("cover", path(cover)), ("lyrics", path(lyrics)), ("mix", path(mix)), ("preparedArtwork", .none), ("voicePreview", path(preview)),
                ("transcript", path(transcript)), ("recognised", path(recognised)), ("acousticReport", path(acoustic?.path)), ("outputFolder", path(output)),
                ("output", .none), ("neutralCover", .bool(isNeutral)),
                ("companions", .dict(PyDict(found.keys.map { key in (key, found[key]!.string.map { path($0) } ?? found[key]!) }))),
            ]))),
            ("settings", .dict(settings)),
            ("analysis", .dict(PyDict(SongOpener.analysisKeys.map { ($0, settings[$0] ?? .none) }))),
            ("timing", .dict(PyDict([
                ("written", timingSource == nil ? timeline(draft, draft?.lines) : .none), ("performance", timeline(performed, performed?.lines)),
                ("observation", timeline(observation, observation?.lines)), ("source", timingSource.map(PyValue.str) ?? .none),
                ("generated", timingSource.map { .bool($0 == "performance") } ?? .none), ("saved", saved.map(PyValue.dict) ?? .none),
            ]))),
            ("acoustic", .dict(PyDict([("pilot", pilot.map(PyValue.dict) ?? .none), ("projection", projection), ("ownership", ownership), ("shared", shared.map(PyValue.dict) ?? .none)] + timed))),
            ("music", .dict(PyDict([("evidence", .none), ("structure", structure ?? .none), ("analysis", .dict(analysis)), ("voiceWave", voiceWave),
                                    ("stems", stems.isEmpty ? .none : .list(stems.map { .dict($0.dictValue!.with(("path", path($0["path"]?.string)))) }))]))),
            ("direction", .dict(PyDict([("snapshot", .none), ("saved", path(project?.direction)), ("artwork", .none)]))),
            ("stages", .list(rows)),
        ])
        try Task.checkCancellation()
        return Prepared(document: try SongDocument.write(document, into: folder), mix: mix, evidence: evidence, work: work,
                        recogniser: rows.first { $0["stage"]?.string == "recognition" }?["engine"]?.string)
    }

    // MARK: Parts

    /// `app.automation_active`.
    static func followsMusic(_ settings: PyDict) -> Bool {
        settings.text("automationPreset", "off") != "off" || settings.flag("automationRoutes") || settings["director"] == .bool(true)
    }

    /// `app.audio_duration`.
    static func seconds(_ path: String, _ ffprobe: String?) -> Double? {
        let own = try? AudioDecoder.info(URL(fileURLWithPath: path)), exact = own.map { pyRound(Double($0.frames) / Double($0.rate), 6) }
        if let own, own.lossless, own.frames > 0 { return exact }
        guard let ffprobe else { return exact }
        let answer = try? HelperProcess(URL(fileURLWithPath: ffprobe), ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", path],
                                        timeout: 30, captureOutput: true).runAndWait()
        return answer.flatMap { Double(String(decoding: $0, as: UTF8.self).stripped) }
    }

    /// `app.prepare_evidence`.
    private func measure(_ settings: PyDict, _ work: inout [String]) async throws -> MusicEvidence {
        // Stems that were supplied for this song count, whatever the queue does with others.
        let mode = item.hasSuppliedStems && settings.text("stemMode") == "master" ? "automatic" : settings.text("stemMode", "automatic"), wanted: Set<String> = mode == "two-stem" ? ["vocals", "accompaniment"] : mode == "multi-stem" ? ["vocals", "drums", "bass", "instrument"] : []
        let stems = item.stems
        var sources = try StemSources(item.audio, mode: mode, ffprobe: context.ffprobe, vocal: stems.isEmpty ? item.vocals : nil, declared: stems.isEmpty ? nil : stems)
        var missing: String?
        if !wanted.isSubset(of: sources.tracks.map(\.role)) {
            if mode == "multi-stem" { missing = "This version of Protoke cannot separate drums and bass. Supply those stems beside the song to use them." }
            else {
                do {
                    let parts = try await separate(accompaniment: true, &work)
                    log(parts.isReused ? "Reusing separated musical stems." : "Prepared musical stems.")
                    sources = try StemSources(item.audio, mode: mode, ffprobe: context.ffprobe, vocal: stems.isEmpty ? item.vocals : nil,
                                              separated: [("vocals", parts.voice), ("accompaniment", parts.accompaniment)], declared: stems.isEmpty ? nil : stems)
                } catch let error where !Task.isCancelled { missing = error.localizedDescription }
            }
        }
        var warnings = sources.warnings
        if let missing { warnings.append("Using available audio sources. \(missing)") }
        warnings.forEach(log)
        var evidence = try MusicEvidence(sources.tracks, quality: settings.text("acousticQuality", "standard"), cache: context.cache + "/musical", ffmpeg: context.ffmpeg,
                                         cancelled: { Task.isCancelled }, progress: { log($1) })
        evidence.warnings = warnings
        return evidence
    }

    /// The lead vocals that came with the song, on the master's clock. A stem that starts at another time is copied into place.
    private func suppliedVoice(_ duration: Double) throws -> String? {
        guard let stem = item.supplied.first(where: { $0["role"]?.string == "vocals" }), let path = stem["path"]?.string else { return nil }
        let offset = Double(stem["offsetUs"]?.integer ?? 0) / 1e6, isAligned = stem["checked"] == .bool(true)
        let length = Self.seconds(path, context.ffprobe) ?? 0
        if offset == 0, abs(length - duration) <= 0.075 { return path }
        guard isAligned, length > 0 else { log("The lead vocals do not match the length of the song. Using the original song instead."); return nil }
        let key = FileIdentity.sha256(of: Data("\(stem["sha256"]?.string ?? "") \(offset) \(duration)".utf8)).prefix(24), folder = context.cache + "/vocals"
        let copy = "\(folder)/aligned-\(key).wav"
        if !TrackDiscovery.isFile(copy) {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try StemMix.place(path, at: offset, seconds: duration, into: copy, ffmpeg: context.ffmpeg)
        }
        log("Lined the lead vocals up with the song.")
        return copy
    }

    /// The voice alone, when a stem of the song's own length has it.
    private func voice(_ settings: PyDict, _ companions: TrackDiscovery.Companions, _ evidence: MusicEvidence?, _ duration: Double, _ stages: inout StageRecords, _ work: inout [String]) async throws -> String? {
        if item.hasSuppliedStems, let voice = try suppliedVoice(duration) {
            stages.report("vocals", StageStatus.succeeded, "The supplied lead vocals were used.")
            return voice
        }
        let offered = evidence != nil && settings.text("stemMode", "automatic") != "master" ? evidence!.voice : item.vocals ?? companions.vocals
        var mismatched = false
        if let offered {
            if let length = Self.seconds(offered, context.ffprobe), length > 0, abs(length - duration) <= 0.075 {
                stages.report("vocals", StageStatus.succeeded, "A vocal stem was used.")
                return offered
            }
            log("The vocal stem has a different length. Using the original song instead.")
            mismatched = true
        }
        guard !settings.flag("lyricFree") else { return nil }
        if let separated = Self.separatedVoice(item.audio, settings, cache: context.cache) {
            log("Isolated vocal: \((separated as NSString).lastPathComponent) (reused)")
            stages.report("vocals", StageStatus.succeeded, "The voice was separated from the mix.")
            return keep(separated, settings)
        }
        var reason = "The voice could not be separated, so the full mix was used."
        if Self.separatesVoice(settings) {
            do {
                let parts = try await separate(accompaniment: false, &work)
                log("Isolated the vocal\(parts.isReused ? " (reused)" : "")")
                stages.report("vocals", StageStatus.succeeded, "The voice was separated from the mix.")
                return keep(parts.voice, settings)
            } catch let error where !Task.isCancelled {
                log("Vocal separation: \(error.localizedDescription) Using the full mix instead.")
                if tools.separator?.hasModel == false { reason = "The separation model is not set up, so the full mix was used." }
            }
        }
        if mismatched { stages.report("vocals", StageStatus.fallback, "The vocal stem has a different length, so the full mix was used.") }
        else if settings.flag("separateVocals") { stages.report("vocals", StageStatus.fallback, reason) }
        else { stages.report("vocals", StageStatus.disabled, "The full mix was used.") }
        return nil
    }

    /// The voice, and what remains, from the bundled separator. They are kept by what the recording
    /// contains, so a song that is moved or renamed is not separated again.
    private func separate(accompaniment: Bool, _ work: inout [String]) async throws -> (voice: String, accompaniment: String, isReused: Bool) {
        guard let separator = tools.separator else { throw PreparedState.Unsupported("This build cannot separate voices.") }
        guard separator.hasModel else { throw PreparedState.Unsupported("The separation model is not set up. Settings can install it.") }
        let key = FileIdentity.sha256(of: Data("\(try FileIdentity.known(item.audio)):\(separator.identity):1".utf8)).prefix(32)
        let folder = "\(context.cache)/vocals/\(key)", voice = folder + "/Vocals.wav", other = folder + "/Accompaniment.wav"
        if TrackDiscovery.isFile(voice), !accompaniment || TrackDiscovery.isFile(other) { return (voice, other, true) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        advance("separating", 0)
        log("Separating the voice from the mix")
        let source = try SongAudio.readable(item.audio, ffmpeg: context.ffmpeg, folder: self.folder), advance = advance
        let answer = try await LineTool(separator.command + ["--vocals", voice] + (accompaniment ? ["--accompaniment", other] : []) + [source], environment: tools.environment).run { line in
            guard line.hasPrefix("progress:"), let fraction = Double(line.dropFirst(9).prefix { $0 != " " }) else { return }
            advance("separating", max(0, min(1, fraction)))
        }
        guard answer.status == 0, TrackDiscovery.isFile(voice), !accompaniment || TrackDiscovery.isFile(other) else {
            throw PreparedState.Unsupported((try? PyValue.parse(answer.output))?["error"]?.string ?? "The separator stopped (code \(answer.status)).")
        }
        work.append("Vocal separation")
        return (voice, other, false)
    }

    /// Leaves a copy beside the song for whoever asked to keep it. The preparation goes on either way.
    private func keep(_ voice: String, _ settings: PyDict) -> String {
        let beside = PythonText.splitExtension(item.audio).stem + "_(Vocals).wav"
        guard settings.flag("keepVocalStem"), !FileManager.default.fileExists(atPath: beside) else { return voice }
        do {
            try FileManager.default.copyItem(atPath: voice, toPath: beside)
            log("Kept the vocal beside the track: \((beside as NSString).lastPathComponent)")
        } catch { log("The vocal could not be kept beside the track: \(error.localizedDescription)") }
        return voice
    }

    static func separatesVoice(_ settings: PyDict) -> Bool {
        settings.flag("separateVocals") && !settings.flag("lyricFree") && !(followsMusic(settings) && settings.text("stemMode", "automatic") != "automatic")
    }

    /// The voice separated from this recording earlier, by the name `separate.cache_key` gives it.
    static func separatedVoice(_ audio: String, _ settings: PyDict, cache: String) -> String? {
        guard separatesVoice(settings), let stamp = FileStamp(URL(fileURLWithPath: audio)) else { return nil }
        let name = String(String.UnicodeScalarView(PythonText.splitExtension((audio as NSString).lastPathComponent).stem.unicodeScalars.prefix(60)))
        return ["uvr", "demucs"].lazy.map { engine in
            let key = "\(PythonPath.normalised(audio)):\(stamp.size):\(stamp.modified / 1_000_000_000):\(settings["separationQuality"]?.string ?? "fast"):\(engine)"
            return "\(cache)/vocals/\(name)-\(FileIdentity.sha256(of: Data(key.utf8)).prefix(16)).wav"
        }.first { FileStamp(URL(fileURLWithPath: $0)).map { $0.size > 0 } ?? false }
    }

    /// Timed words someone put next to the song, if they are on its clock.
    private func transcriptBeside(_ duration: Double) -> String? {
        let stem = PythonText.splitExtension(item.audio).stem
        guard let path = [stem + ".words.json", stem + ".json"].first(where: TrackDiscovery.isFile) else { return nil }
        if let words = try? Transcript.load(path).words, !words.isEmpty, words.allSatisfy({ 0 <= $0.start && $0.start < $0.end && $0.end <= duration + 0.075 }) { return path }
        log("The transcript beside the song does not match its audio clock.")
        return nil
    }

    private static func phrases(_ words: [Word]) -> String {
        LyricLayout.group(words, Array(words.indices)).map { $0.map { words[$0].text }.joined(separator: " ") }.joined(separator: "\n")
    }

    /// Why these recognised words must not be re-timed, or nil (`app.saved_timing`).
    private func savedTiming(_ voice: String?, _ words: [Word], _ written: [String]?, _ duration: Double) throws -> String? {
        var baseline = words
        if let written {
            let draft = try TimingDraft(path: PythonText.splitExtension(item.audio).stem + ".sync.json", lines: PerformedTiming.value(LyricAlignment.align(words, to: written).lines), duration: .float(duration))
            if !draft.edits.order.isEmpty { return "Keeping your timing corrections, so music-aware timing was not applied." }
            baseline = try draft.resolved().words
        }
        guard item.project != nil, try SavedPerformance.isMade(from: item.audio, voice, words, written?.joined(separator: "\n") ?? Self.phrases(words), baseline) else { return nil }
        return "Keeping this project's saved word timing. Add the original song again for music-aware timing."
    }
}
