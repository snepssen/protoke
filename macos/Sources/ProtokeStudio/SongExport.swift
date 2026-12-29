import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// Exports: which songs, where to, and what happens when one fails or someone
/// stops them (`app.studio_render`, `app.studio_render_plan`).
extension SongQueue {
    /// Moves every song's video to a folder somebody chose for this export, or back beside the song. Without the choice nothing changes.
    func chooseDestination(_ body: PyValue) throws {
        guard let chosen = body["outputDir"] else { return }
        let folder = chosen.ifTruthy?.string
        if let folder {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue, FileManager.default.isWritableFile(atPath: folder) else {
                throw Failure("The export folder is not available. Choose another one.")
            }
        }
        func place(_ song: PreparedState) -> String { folder ?? (song.audio as NSString).deletingLastPathComponent }
        let names = songs.values.map { TrackDiscovery.join(place($0.song), $0.song.outputName).lowercased() }
        guard Set(names).count == names.count else { throw Failure("Two of these songs have the same name. Export them to different folders.") }
        for (index, open) in songs {
            open.song.settings["outputDir"] = folder.map(PyValue.str) ?? PyValue.none
            open.song.outputFolder = place(open.song)
            board.update(index, board.row(index).text("state"), PyDict([("output", open.song.outputPath.map(PyValue.str) ?? .none)]))
        }
    }

    /// - `again` in the request: songs that have their video already may get another one, for a look that has changed since.
    func exportPlan(_ body: PyValue) throws -> [(index: Int, policy: String)] {
        let given = body["outputs"] ?? .dict(PyDict()), failedOnly = body["retryFailed"] == .bool(true), again = body["again"] == .bool(true)
        guard let choices = given.dictValue else { throw Failure("Choose how to handle existing outputs.") }
        let plan = try songs.keys.sorted().compactMap { index -> (index: Int, policy: String)? in
            let state = board.row(index).text("state")
            guard again || !["exported", "skipped"].contains(state), (state == "failedRender") == failedOnly else { return nil }
            let policy = choices["\(index)"] ?? .str(body["protectOutputs"] == .bool(true) ? "protect" : "replace")
            guard let policy = policy.string, ["protect", "replace", "keep", "skip"].contains(policy) else { throw Failure("Unknown export conflict choice.") }
            if policy == "protect", let output = songs[index]!.song.outputPath, (try? FileManager.default.attributesOfItem(atPath: output)) != nil {
                throw VideoFile.Exists(name: (output as NSString).lastPathComponent)
            }
            return (index, policy)
        }
        guard !plan.isEmpty else { throw Failure("There are no songs ready to export.") }
        return plan
    }

    func export(_ plan: [(index: Int, policy: String)]) async {
        var stopped = false
        let context = await services.context()
        for (index, policy) in plan {
            guard let open = songs[index] else { continue }
            do {
                try check()
                if policy == "skip" { board.update(index, "skipped", PyDict([("error", .none)])); continue }
                board.set(("current", .str(open.song.name)), ("itemIndex", .int(index)), ("progress", 0.0))
                board.update(index, "exporting", PyDict([("error", .none)]))
                open.composer.context = context
                let output = try await Exporter(open: open, context: context, board: board, services: services).video(policy, self)
                board.append("results", output)
                await services.event("ENCODE.COMPLETED", PyDict())
                board.update(index, "exported", PyDict([("output", .str(output)), ("error", .none)]))
            } catch {
                if board.isCancelled {
                    board.update(index, "ready")
                    stopped = true
                    break
                }
                await services.event("RENDER.FAILED", PyDict())
                board.log("ERROR (\(open.song.name)): \(error.localizedDescription)")
                board.update(index, "failedRender", PyDict([("error", .str(error.localizedDescription))]))
            }
        }
        if stopped {
            await services.event("ENCODE.CANCELLED", PyDict())
            board.log("Render stopped. Completed videos were kept.")
        }
        let errors = board.errors
        board.set(("stage", "finished"), ("progress", 1.0), ("errors", .list(errors)), ("rendering", false),
                  ("status", .str(stopped ? "cancelled" : errors.isEmpty ? "done" : board.results.isEmpty ? "failed" : "partial")))
    }

    /// A few seconds drawn as the export would (`app.studio_clip`). Where Metal shows the live preview, Compatibility draws them.
    func clip(_ open: OpenSong, _ body: PyValue, _ context: StudioContext) async throws -> PyValue {
        guard let position = body["position"], position.isNumber, let at = position.number, at >= 0, at <= open.song.duration else { throw Failure("Choose a valid preview position.") }
        let timeline = try words(open, body)
        Look.apply(body.dictValue ?? PyDict(), to: &open.song.settings, defaults: context.defaults)
        let settings = open.song.settings, exporter = Exporter(open: open, context: context, board: board, services: services)
        if let renderer = context.renderer, !renderer.isMetal, settings.text("renderer") != "compatibility" {
            guard let problem = open.composer.problem else {
                try await exporter.clip(timeline, at: at, drawnBy: renderer, self)
                return .dict(PyDict([("preview", true)]))
            }
            if Exporter.isAutomated(settings) || settings.text("renderer") == "native" { throw Failure(problem) }
        }
        try await exporter.clip(timeline, at: at, self)
        return .dict(PyDict([("preview", true)]))
    }
}

/// Draws one prepared song into its video (`app.render_item`, `app.render_video`).
///
/// The native renderer draws the same composition as the preview. FFmpeg draws
/// it when the look or the machine needs that, always adds the sound, and
/// encodes the renderer's frames when the hardware encoder fails.
struct Exporter {
    typealias Failure = PreparedState.Unsupported
    let open: OpenSong, context: StudioContext, board: SongQueue.Board, services: StudioServices

    private var song: PreparedState { open.song }
    private var settings: PyDict { open.song.settings }

    /// Looks that only a graphics renderer draws.
    static func isAutomated(_ settings: PyDict) -> Bool {
        settings.text("automationPreset", "off") != "off" || settings.flag("automationRoutes") || settings["director"] == .bool(true)
    }

    private func check() throws { if board.isCancelled { throw SongQueue.Stopped() } }

    /// - policy: what to do with a file of the same name.
    /// - Returns: the finished video.
    func video(_ policy: String, _ queue: isolated SongQueue) async throws -> String {
        guard let output = song.outputPath else { throw Failure("This song has no output folder.") }
        guard let ffmpeg = context.ffmpeg else { throw Failure("No ffmpeg with subtitle (libass) support was found.") }
        let format = try VideoFormat.named(settings.text("format"))
        try check()
        board.set(("stage", "styling"))
        let timeline = try song.published(), shown = song.presented(timeline), direction = try open.composer.direct(timeline)
        // Beside the song these stay, for other players and for looking into. A folder somebody chose gets the video alone.
        let isHome = ProjectManifest.realPath((output as NSString).deletingLastPathComponent) == ProjectManifest.realPath((song.audio as NSString).deletingLastPathComponent)
        let aside = isHome ? nil : try folder("tracks-", in: open.folder)
        defer { if let aside { try? FileManager.default.removeItem(atPath: aside) } }
        func beside(_ data: Data, _ suffix: String) throws -> String {
            let path = PythonPath.replacingSuffix(aside.map { TrackDiscovery.join($0, (output as NSString).lastPathComponent) } ?? output, with: suffix)
            try data.write(to: URL(fileURLWithPath: path))
            return path
        }
        let lyrics = try beside(Data(song.lyrics(shown, plan: direction.map { .dict($0.plan) }).utf8), ".ass")
        board.log("Styled \(shown.words.count) words · \(format.width)x\(format.height)")
        board.set(("progress", 0.40))
        var face: String?
        let chosen = settings.text("renderer", "automatic"), surface = chosen != "compatibility" && context.renderer != nil
        if FaceTrack.isShown(settings, direction?.plan) {
            if surface, FaceTrack.curved(settings) {
                _ = try beside(open.composer.face.document(song, timeline, plan: direction?.plan, surface: true, context: context), ".face.visor.json")
            }
            face = try beside(open.composer.face.document(song, timeline, plan: direction?.plan, surface: false, context: context), ".face.ass")
            services.used("Character performance")
        }
        try check()
        services.used("Composition")

        let automated = Self.isAutomated(settings)
        var problem: String?, published: String?, motions: [String] = []
        if chosen != "compatibility" {
            problem = open.composer.problem ?? (context.renderer == nil ? "The native rendering executable is unavailable." : nil)
            if problem == nil {
                do { published = try await native(timeline, output, policy, ffmpeg, queue) }
                catch let retry as RetryNeeded { throw retry }
                catch {
                    try check()
                    problem = error.localizedDescription
                }
            }
        }
        if let problem, !automated {
            if chosen == "native" { throw Failure("\(problem) Choose the Compatibility renderer to export this composition.") }
            if context.renderer != nil { board.log("Using the compatibility renderer. \(problem)") }
        }
        if published == nil {
            try open.composer.listen()
            let analysis = MusicAnalysis(song.analysis, song)
            var scene = FlatScene(audio: song.audio, duration: song.duration, format: format, cover: song.cover, direction: direction?.plan, lyrics: lyrics, face: face,
                                  words: shown.words, analysis: analysis, preset: settings.text("preset", "medium"), automated: automated, problem: problem)
            scene.publish = { staged in try board.commit { try VideoFile.publish(staged, to: output, policy: policy) } }
            (published, motions) = try await flat(scene, beside: output, ffmpeg, queue)
        }
        do { try await services.exported(.dict(settings), motions) } catch { board.log("Could not record render statistics: \(error.localizedDescription)") }
        board.log("Done: \(published!)")
        return published!
    }

    private func folder(_ prefix: String, in place: String) throws -> String {
        let path = place + "/" + prefix + UUID().uuidString.prefix(8).lowercased()
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return path
    }

    private var progress: @Sendable (Double) -> Void {
        let board = board, duration = song.duration
        return { done in board.set(("progress", .float(0.40 + min(done / duration, 1) * 0.60))) }
    }

    private func event(_ code: String, _ renderer: String, _ encoder: String, _ width: Int, _ height: Int, _ queue: isolated SongQueue) async {
        await services.event(code, PyDict([("renderer", .str(renderer)), ("encoder", .str(encoder)), ("width", .int(width)), ("height", .int(height)), ("fps", 60)]))
    }

    /// Runs a tool and adds what stopped it to the support log.
    private func run(_ tool: VideoTool, _ progress: (@Sendable (Double) -> Void)? = nil, _ queue: isolated SongQueue) async throws {
        do { try await tool.run(progress: progress) } catch let failure as VideoTool.Failure {
            await services.event(failure.code, PyDict())
            throw failure
        }
    }

    // MARK: Native

    /// The export ran for a while before its encoder failed. Starting over is for someone to decide.
    struct RetryNeeded: LocalizedError { let errorDescription: String? }

    private func native(_ timeline: Timeline, _ output: String, _ policy: String, _ ffmpeg: String, _ queue: isolated SongQueue) async throws -> String {
        let renderer = context.renderer!
        // Beside the video, so the finished file moves to its name in one step.
        let work = try folder(".protoke-gpu-", in: (output as NSString).deletingLastPathComponent)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let made = try open.composer.compose(into: work, timeline: timeline)
        let scene = work + "/composition.json", muxed = work + "/export.mp4", video = work + "/video.mp4"
        try PyValue.dict(made.recipe).dumped().write(to: URL(fileURLWithPath: scene))
        let width = made.recipe["width"]!.integer!, height = made.recipe["height"]!.integer!
        board.set(("stage", "rendering"))
        let family = renderer.isMetal ? "metal" : "webgpu", compositor = renderer.isMetal ? "Metal" : "WebGPU", frames = [renderer.tool, scene, "--output", "-"]
        /// Frames through a pipe into FFmpeg's software encoder.
        func piped(_ queue: isolated SongQueue) async throws {
            await event("RENDER.STARTED", family, "libx264", width, height, queue)
            board.log("Rendering with \(compositor) and FFmpeg software H.264…")
            let command = Self.pipe(ffmpeg, width, height, song.audio, Self.softwareEncoder + ["-preset", "veryfast", "-b:v", "12000000"], muxed)
            try await run(VideoTool("Portable GPU render", command, from: frames), progress, queue)
        }
        /// Through the pipe into the graphics card's encoder. False when it failed early enough to start over without asking.
        func pipedToDevice(_ queue: isolated SongQueue) async throws -> Bool {
            guard let device = try await HardwareEncoders.shared.choose(ffmpeg: ffmpeg, ffprobe: context.ffprobe, width: width, height: height, fps: 60) else { return false }
            await event("RENDER.STARTED", family, device.name, width, height, queue)
            board.log("Rendering with \(compositor) and FFmpeg \(device.name)…")
            let command = Self.pipe(ffmpeg, width, height, song.audio, ["-c:v", device.name] + device.options + ["-b:v", "12000000"], muxed, setup: device.setup ?? []), began = Date()
            do { try await run(VideoTool(device.name, command, from: frames), progress, queue) } catch {
                try check()
                if let failure = error as? VideoTool.Failure, failure.code.hasPrefix("RENDER.") { throw failure }
                await HardwareEncoders.shared.failed(device, width: width, height: height, fps: 60)
                if Date().timeIntervalSince(began) > 10 { throw RetryNeeded(errorDescription: "\(error.localizedDescription) Retry this export to use software encoding.") }
                await services.event("ENCODE.FALLBACK", PyDict([("renderer", .str(family)), ("encoder", "libx264"), ("cause", "ENCODE.FAILED")]))
                board.log("Retrying with software video encoding. \(error.localizedDescription)")
                return false
            }
            return true
        }
        if renderer.encodes {
            await event("RENDER.STARTED", "metal", "h264_videotoolbox", width, height, queue)
            board.log("Rendering with Metal and the H.264 hardware encoder…")
            var encoded = true
            do { try await run(VideoTool("Native rendering", [renderer.tool, scene, "--output", video, "--bitrate", "12000000"]), progress, queue) } catch {
                try check()
                board.log("Retrying Metal composition with software video encoding. \(error.localizedDescription)")
                encoded = false
            }
            if encoded {
                try await run(VideoTool("ffmpeg", [ffmpeg, "-y", "-i", video, "-i", song.audio, "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac", "-b:a", "320k",
                                                   "-movflags", "+faststart", "-progress", "pipe:1", "-nostats", "-loglevel", "error", muxed]), nil, queue)
            } else { try await piped(queue) }
        } else {
            if try await !pipedToDevice(queue) { try await piped(queue) }
        }
        let published = try board.commit { try VideoFile.publish(muxed, to: output, policy: policy) }
        services.used("Rendering")
        services.used("Muxing", "ffmpeg")
        return published
    }

    private static let softwareEncoder = ["-vf", "scale=out_color_matrix=bt709,format=yuv420p", "-c:v", "libx264"]

    /// FFmpeg taking a renderer's frames and adding the sound (`render_composition.frame_pipe_command`).
    private static func pipe(_ ffmpeg: String, _ width: Int, _ height: Int, _ audio: String, _ encoder: [String], _ output: String, setup: [String] = [], excerpt: (start: Double, length: Double)? = nil) -> [String] {
        var command = [ffmpeg] + setup
        command += ["-y", "-f", "rawvideo", "-pix_fmt", "bgra", "-video_size", "\(width)x\(height)", "-framerate", "60/1", "-i", "pipe:0"]
        if let excerpt { command += ["-ss", String(format: "%.6f", excerpt.start), "-t", String(format: "%.6f", excerpt.length)] }
        command += ["-i", audio, "-map", "0:v:0", "-map", "1:a:0"]
        command += encoder
        command += ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart",
                    "-progress", "pipe:1", "-nostats", "-loglevel", "error", output]
        return command
    }

    // MARK: Compatibility

    private struct FlatScene {
        let audio: String, duration: Double, format: VideoFormat, cover: String, direction: PyDict?, lyrics: String, face: String?, words: [PyDict]
        let analysis: MusicAnalysis?, preset: String, automated: Bool, problem: String?
        var publish: (String) throws -> String = { $0 }
    }

    /// FFmpeg draws and encodes everything (`app.render_video` without a native renderer).
    private func flat(_ scene: FlatScene, beside output: String, _ ffmpeg: String, _ queue: isolated SongQueue) async throws -> (String, [String]) {
        if FaceTrack.curved(settings) { board.log("Using the flat visor with Compatibility.") }
        if scene.automated {
            throw Failure("\(scene.problem ?? "The Compatibility renderer is selected.") Musical automation requires Native GPU. Choose a supported Look or turn off musical automation.")
        }
        let format = scene.format, scratch = try folder("protoke-render-", in: ProjectManifest.realPath(FileManager.default.temporaryDirectory.path))
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let layout = scene.direction?["layout"], isBlack = layout != nil && layout!["artFrame"]?.ifTruthy == nil
        let cover = try await background(isBlack ? SongOpener.neutralArtwork(scratch, black: true) : scene.cover, format, fits: layout?["framing"]?.string == "fit", in: scratch, ffmpeg, queue)
        var equaliser: String?, commands: String?, motion: PartyMotion.Map?, motions: [String] = []
        if settings.text("waveform", "off") != "off", let analysis = scene.analysis {
            let path = scratch + "/equaliser.ass"
            try Data(Equaliser.document(analysis, format, settings, song.palette(), scene.words).utf8).write(to: URL(fileURLWithPath: path))
            equaliser = path
        }
        if settings.text("visualMode") == "party", let analysis = scene.analysis {
            (commands, motion, motions) = try party(analysis, format, scene.duration, scratch)
        }
        try check()
        await event("RENDER.COMPATIBILITY", "compatibility", "libx264", format.width, format.height, queue)
        let (filters, sound) = Compatibility.graph(format.width, format.height, settings, lyrics: scene.lyrics, face: scene.face, equaliser: equaliser, party: commands, motion: motion)
        var command = [ffmpeg, "-y", "-loop", "1", "-framerate", "60", "-i", cover, "-i", scene.audio]
        if let motion { command += ["-f", "rawvideo", "-pixel_format", "gray16le", "-video_size", motion.size, "-framerate", "60", "-i", motion.path] }
        command += ["-filter_complex", filters, "-map", "[video]", "-map", sound, "-c:v", "libx264", "-preset", scene.preset, "-crf", "18", "-pix_fmt", "yuv420p", "-r", "60",
                    "-c:a", "aac", "-b:a", "320k", "-shortest", "-movflags", "+faststart", "-progress", "pipe:1", "-nostats", "-loglevel", "error",
                    "-t", String(format: "%.6f", scene.duration)]
        board.log("Rendering video with ffmpeg…")
        board.set(("stage", "rendering"))
        let work = try folder(".protoke-render-", in: (output as NSString).deletingLastPathComponent), staged = work + "/render.mp4"
        defer { try? FileManager.default.removeItem(atPath: work) }
        try await run(VideoTool("ffmpeg", command + [staged]), progress, queue)
        let published = try scene.publish(staged)
        services.used("Rendering", "ffmpeg")
        services.used("Muxing", "ffmpeg")
        return (published, motions)
    }

    /// The artwork at the output's size (`app.prepare_cover`).
    private func background(_ cover: String, _ format: VideoFormat, fits: Bool, in folder: String, _ ffmpeg: String, _ queue: isolated SongQueue) async throws -> String {
        let size = "\(format.width):\(format.height)", target = folder + "/background.png"
        let frame = fits ? "scale=\(size):force_original_aspect_ratio=decrease,pad=\(size):(ow-iw)/2:(oh-ih)/2:color=black" : "scale=\(size):force_original_aspect_ratio=increase,crop=\(size)"
        do { _ = try await HelperProcess(URL(fileURLWithPath: ffmpeg), ["-y", "-i", cover, "-vf", frame + ",setsar=1", "-frames:v", "1", target]).run() } catch {
            try check()
            throw Failure("Cover art preparation failed: \(error.localizedDescription)")
        }
        return target
    }

    /// `app.prepare_party`.
    private func party(_ analysis: MusicAnalysis, _ format: VideoFormat, _ duration: Double, _ folder: String) throws -> (String?, PartyMotion.Map?, [String]) {
        let controls = settings["motionControls"]?.dictValue, extreme = settings.flag("extremeMode")
        if extreme { board.log("WARNING: Extreme strobe enabled — output requires a photosensitivity warning") }
        guard analysis.strength.contains(where: { $0.level > 0 }) else {
            board.log("Party Hard: no audible sections detected")
            return (nil, nil, [])
        }
        board.log("Motion & light: \(analysis.beats.count) detected beats")
        let path = folder + "/party.cmd"
        try Data(Compatibility.commands(analysis.strength, analysis.beats, extreme: extreme, offset: analysis.beatOffset, controls).utf8).write(to: URL(fileURLWithPath: path))
        let commands = Compatibility.escaped(path), strength = controls?.number("frameStrength", 1) ?? 1
        guard controls?.flag("frame") ?? true, strength != 0 else { return (commands, nil, []) }
        let whole = analysis.motion ?? PartyMotion(strength: analysis.strength.map { ($0.time, $0.level) }, beats: analysis.beats)
        let plan = whole.select(settings.text("partyEffect", "shuffle"), seed: song.colourSeed, enabled: controls.map { $0["enabled"]?.listValue?.compactMap(\.string) ?? [] },
                                speed: controls?.number("frameSpeed", 1) ?? 1)
        guard !plan.beats.isEmpty, !plan.order.isEmpty || plan.vhs != nil else { return (commands, nil, []) }
        board.set(("stage", "motion"))
        let map = try plan.writeMap(folder + "/motion.raw", format.width, format.height, duration: duration, origin: analysis.origin, extreme: extreme, strength: strength, check: check)
        return (commands, map, plan.used(from: analysis.origin, duration))
    }

    // MARK: Proof clip

    /// Which frames four seconds around a place are.
    static func proofFrames(at position: Double, duration: Int) -> (first: Int, count: Int) {
        let total = (duration * 60 + 999_999) / 1_000_000, count = min(total, 240)
        return (max(0, min(Int((position - 1) * 60), total - count)), count)
    }

    /// The export's own composition, drawn for four seconds by the renderer that would export it (`app.studio_portable_clip`).
    func clip(_ timeline: Timeline, at position: Double, drawnBy renderer: StudioContext.Renderer, _ queue: isolated SongQueue) async throws {
        guard let ffmpeg = context.ffmpeg else { throw Failure("No ffmpeg with subtitle (libass) support was found.") }
        let place = try folder("clip-", in: open.folder)
        defer { try? FileManager.default.removeItem(atPath: place) }
        let recipe = try open.composer.compose(into: place, timeline: timeline).recipe, scene = place + "/composition.json", staged = place + "/clip.mp4"
        try PyValue.dict(recipe).dumped().write(to: URL(fileURLWithPath: scene))
        let (first, count) = Self.proofFrames(at: position, duration: recipe["duration"]!.integer!)
        guard count > 0 else { throw Failure("The track has no playable audio.") }
        let command = Self.pipe(ffmpeg, recipe["width"]!.integer!, recipe["height"]!.integer!, song.audio, Self.softwareEncoder + ["-preset", "ultrafast", "-crf", "18"], staged,
                                excerpt: (Double(first) / 60, Double(count) / 60))
        try await run(VideoTool("Portable GPU render", command, from: [renderer.tool, scene, "--output", "-", "--start-frame", "\(first)", "--frames", "\(count)"]), nil, queue)
        let target = open.folder + "/preview.mp4"
        _ = try VideoFile.publish(staged, to: target, policy: "replace")
        services.used("Composition")
        services.used("Rendering")
        open.clip = target
    }

    /// Four seconds around a place, small and quick. The tracks are the export's own, cut to the clip.
    func clip(_ timeline: Timeline, at position: Double, _ queue: isolated SongQueue) async throws {
        guard let ffmpeg = context.ffmpeg else { throw Failure("No ffmpeg with subtitle (libass) support was found.") }
        let start = min(max(0, position - 1), max(0, song.duration - 4)), length = min(4, song.duration - start)
        guard length > 0 else { throw Failure("The track has no playable audio.") }
        let place = open.folder + "/clip-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: place) }
        let mix = place + "/mix.wav"
        do { _ = try await HelperProcess(URL(fileURLWithPath: ffmpeg), ["-y", "-v", "error", "-ss", "\(start)", "-i", open.mix, "-t", "\(length)", "-vn", "-c:a", "pcm_s16le", mix], timeout: 30).run() } catch {
            throw Failure("Could not read the selected audio excerpt.")
        }
        let shown = song.presented(timeline), direction = try open.composer.direct(timeline)
        func track(_ document: String, _ name: String) throws -> String {
            try Data(Compatibility.excerpt(document, from: start, length: length).utf8).write(to: URL(fileURLWithPath: place + "/" + name))
            return place + "/" + name
        }
        let lyrics = try track(song.lyrics(shown, plan: direction.map { .dict($0.plan) }), "lyrics.ass")
        let face = FaceTrack.isShown(settings, direction?.plan)
            ? try track(String(decoding: open.composer.face.document(song, timeline, plan: direction?.plan, surface: false, context: context), as: UTF8.self), "face.ass") : nil
        let words = shown.words.filter { $0.number("end", 0) > start && $0.number("start", 0) < start + length }.map { word in
            word.with(("start", .float(max(0, word.number("start", 0) - start))), ("end", .float(min(length, word.number("end", 0) - start))))
        }
        let automated = Self.isAutomated(settings)
        let target = open.folder + "/preview.mp4"
        var scene = FlatScene(audio: mix, duration: length, format: VideoFormat.proof(portrait: settings.text("format") == "portrait"), cover: direction == nil ? open.artwork : song.cover,
                              direction: direction?.plan, lyrics: lyrics, face: face, words: words,
                              analysis: MusicAnalysis(song.analysis, song)?.excerpt(from: start, length: length), preset: "ultrafast", automated: automated, problem: nil)
        scene.publish = { try VideoFile.publish($0, to: target, policy: "replace") }
        _ = try await flat(scene, beside: target, ffmpeg, queue)
        open.clip = target
    }
}
