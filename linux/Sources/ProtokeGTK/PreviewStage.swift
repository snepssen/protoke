import CGtk
import Foundation
import ProtokeCore

/// The permanent composition preview and its transport. They stay in place when the workspace changes.
final class PreviewStage {
    let view = vertical(0)
    private unowned let studio: LinuxStudio
    private let picture = gtk_picture_new()!
    private let sketch = gtk_drawing_area_new()!
    /// Outlines that move Fixed Focus lyrics. They show under the pointer, in the Studio workspace only.
    private let handles = gtk_drawing_area_new()!
    private var sampled = (width: 0.0, height: 0.0, baseline: 0.0)
    private var pointed = false
    private var held: (handle: FocusPlacement.Handle, settings: StudioSettings)?
    private let message = vertical(10)
    private let caption = textLabel("")
    private let issue = textLabel("", wrap: true)
    private let loading = spinner()
    private let transport = horizontal(10)
    private let playButton = gtk_button_new_from_icon_name("media-playback-start-symbolic")!
    private let position = gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, 0, 1, 0.001)!
    private let now = textLabel("0:00.00")
    private let length = textLabel("0:00.00")
    private let focusButton: Widget
    private var moving = false
    private var shown = ""
    private var size: Int32 = 0
    private var artwork: OpaquePointer?
    private var artworkPath: String?

    init(studio: LinuxStudio) {
        self.studio = studio
        // This icon is part of GTK itself, so it needs no icon theme.
        focusButton = iconButton("window-maximize-symbolic", "Full-screen preview (F11)") { [weak studio] in studio?.toggleFocus() }
        let stage = gtk_overlay_new()!
        gtk_widget_add_css_class(stage, "protoke-stage")
        gtk_widget_set_vexpand(stage, 1)
        gtk_widget_set_hexpand(stage, 1)
        gtk_widget_set_size_request(stage, 480, 200)
        gtk_picture_set_can_shrink(gtkOpaque(picture), 1)
        name(picture, "Composition preview")
        gtk_widget_set_has_tooltip(picture, 0)
        gtk_overlay_set_child(gtkOpaque(stage), picture)
        gtk_widget_set_halign(message, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(message, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(message, "protoke-over")
        for (label, vertical) in [(caption, GTK_ALIGN_START), (issue, GTK_ALIGN_END)] {
            gtk_widget_set_halign(label, GTK_ALIGN_START)
            gtk_widget_set_valign(label, vertical)
            gtk_widget_add_css_class(label, "protoke-tag")
            margin(label, 10)
        }
        gtk_widget_set_halign(loading, GTK_ALIGN_END)
        gtk_widget_set_valign(loading, GTK_ALIGN_START)
        margin(loading, 10)
        for overlay in [sketch, handles, message, caption, issue, loading] { gtk_overlay_add_overlay(gtkOpaque(stage), overlay) }

        let ref = Unmanaged.passUnretained(self).toOpaque()
        gtk_drawing_area_set_draw_func(gtkTyped(sketch), { _, cr, width, height, data in
            if let cr, let data { Unmanaged<PreviewStage>.fromOpaque(data).takeUnretainedValue().drawSketch(cr, Double(width), Double(height)) }
        }, ref, nil)

        gtk_drawing_area_set_draw_func(gtkTyped(handles), { _, cr, width, height, data in
            if let cr, let data { Unmanaged<PreviewStage>.fromOpaque(data).takeUnretainedValue().drawHandles(cr, Double(width), Double(height)) }
        }, ref, nil)
        let pointer = gtk_event_controller_motion_new()!
        onDrag(pointer, "enter") { [weak self] _, _ in self?.point(true) }
        onSignal(UnsafeMutablePointer<UInt8>(pointer), "leave") { [weak self] in self?.point(false) }
        gtk_widget_add_controller(handles, pointer)
        let gesture = gtk_gesture_drag_new()!
        gtk_gesture_single_set_button(gesture, 1)
        onDrag(gesture, "drag-begin") { [weak self] x, y in self?.beginDrag(x, y) }
        onDrag(gesture, "drag-update") { [weak self] x, y in self?.moveDrag(x, y) }
        onDrag(gesture, "drag-end") { [weak self] _, _ in self?.endDrag() }
        gtk_widget_add_controller(handles, gesture)

        margin(transport, 6)
        gtk_scale_set_draw_value(gtkTyped(position), 0)
        gtk_widget_set_hexpand(position, 1)
        name(position, "Song position")
        for label in [now, length] { gtk_widget_add_css_class(label, "numeric") }
        onSignal(position, "value-changed") { [weak self] in
            guard let self, !moving else { return }
            self.studio.scrub(gtk_range_get_value(gtkTyped(position)), centre: true)
        }
        onSignal(playButton, "clicked") { [weak self] in self?.studio.togglePlayback() }
        let speed = menu([("0.5", "0.5×"), ("0.75", "0.75×"), ("1.0", "1×")], selected: String(studio.playbackRate)) { [weak studio] rate in
            guard let studio, let rate = Double(rate) else { return }
            studio.playbackRate = rate
            studio.playback?.setRate(rate)
        }
        name(speed, "Playback speed")
        let detail = menu([("0.0", "Automatic"), ("1.0", "Full"), ("0.5", "Half"), ("0.25", "Quarter")], selected: String(studio.previewScale)) { [weak studio] part in
            guard let studio, let part = Double(part) else { return }
            studio.previewScale = part
            studio.requestLiveFrame(supersede: true)
        }
        name(detail, "Preview resolution")
        append(transport, playButton, now, position, length, speed, detail, focusButton)
        append(view, stage, transport)
        gtk_widget_add_tick_callback(view, { _, _, data in
            if let data { Unmanaged<PreviewStage>.fromOpaque(data).takeUnretainedValue().tick() }
            return 1
        }, ref, nil)
    }

    deinit { if let artwork { g_object_unref(UnsafeMutableRawPointer(artwork)) } }

    /// The width in pixels a frame is asked for.
    var pixels: Int { Int(gtk_widget_get_width(picture) * gtk_widget_get_scale_factor(picture)) }

    private func tick() {
        studio.tick()
        let width = gtk_widget_get_width(picture)
        if width != size {
            size = width
            studio.requestLiveFrame(supersede: true)
        }
    }

    func moved() {
        moving = true
        gtk_range_set_value(gtkTyped(position), studio.cursor)
        moving = false
        gtk_label_set_text(gtkOpaque(now), clock(studio.cursor))
    }

    func update() {
        let track = studio.track, running = studio.job?.running == true
        moving = true
        gtk_range_set_range(gtkTyped(position), 0, max(0.001, studio.duration))
        moving = false
        moved()
        gtk_label_set_text(gtkOpaque(length), clock(studio.duration))
        let playing = studio.playback?.playing == true
        gtk_button_set_icon_name(gtkTyped(playButton), playing ? "media-playback-pause-symbolic" : "media-playback-start-symbolic")
        name(playButton, playing ? "Pause (Space)" : "Play (Space)")
        sensitive(transport, track != nil && !running)
        sensitive(playButton, studio.playback != nil && studio.playback?.error == nil)
        sensitive(focusButton, studio.liveRenderer != nil || studio.focused)
        visible(loading, studio.previewBusy)
        visible(issue, studio.previewIssue != nil)
        gtk_label_set_text(gtkOpaque(issue), studio.previewIssue ?? "")

        // What stands in for the composition while there is none.
        let state = track != nil ? (studio.previewFallback ?? "") : studio.api == nil ? "opening" : studio.songs.isEmpty ? "empty" : "sketch"
        visible(sketch, state == "sketch")
        visible(caption, state == "sketch")
        gtk_label_set_text(gtkOpaque(caption), running ? "Preparing · the rendered composition appears when it finishes"
                           : "Layout sketch · the rendered composition appears after preparation")
        if state == "sketch" { gtk_widget_queue_draw(sketch) }
        let placing = FocusPlacement.isOn(studio.settings) && studio.stage == .studio && !studio.focused && !running
        visible(handles, placing && ["", "sketch"].contains(state))
        gtk_widget_queue_draw(handles)
        if track == nil || studio.previewFallback != nil { gtk_picture_set_paintable(gtkOpaque(picture), nil) }
        guard state != shown else { return }
        shown = state
        clearBox(message)
        visible(message, !["", "sketch"].contains(state))
        switch state {
        case "", "sketch": break
        case "opening": append(message, textLabel("Opening the studio…"))
        case "empty":
            append(message, heading("Add a song"),
                   centred("Drop audio, a folder or a saved Protoke project here. Artwork, lyrics and stems beside the song are found automatically."),
                   button("Add Song / Stems…", primary: true) { [weak studio] in studio?.importFiles() })
        default:
            let actions = horizontal()
            gtk_widget_set_halign(actions, GTK_ALIGN_CENTER)
            append(actions, button("Render Proof Clip") { [weak studio] in studio?.renderProofClip() },
                   button("Retry Live Preview") { [weak studio] in studio?.refreshPreview() })
            append(message, centred(state), actions)
        }
    }

    private func centred(_ text: String) -> Widget {
        let label = textLabel(text, wrap: true)
        gtk_label_set_max_width_chars(gtkOpaque(label), 52)
        gtk_label_set_justify(gtkOpaque(label), GTK_JUSTIFY_CENTER)
        gtk_label_set_xalign(gtkOpaque(label), 0.5)
        return label
    }

    func present(_ frame: PreviewFrame) {
        guard let bytes = frame.pixels.withUnsafeBytes({ g_bytes_new($0.baseAddress, UInt($0.count)) }) else { return }
        let texture = gdk_memory_texture_new(Int32(frame.width), Int32(frame.height), GDK_MEMORY_B8G8R8A8, bytes, UInt(frame.width * 4))
        g_bytes_unref(bytes)
        guard let texture else { return }
        gtk_picture_set_paintable(gtkOpaque(picture), texture)
        g_object_unref(UnsafeMutableRawPointer(texture))
    }

    // MARK: Placing Fixed Focus lyrics

    /// The picture inside a widget of this size.
    private func frame(_ width: Double, _ height: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        let ratio = studio.settings["format"]?.text == "portrait" ? 9.0 / 16 : 16.0 / 9
        let w = min(width, height * ratio), h = w / ratio
        return ((width - w) / 2, (height - h) / 2, w, h)
    }

    private var handleFrame: (x: Double, y: Double, width: Double, height: Double) {
        frame(Double(gtk_widget_get_width(handles)), Double(gtk_widget_get_height(handles)))
    }

    private func point(_ inside: Bool) {
        pointed = inside
        gtk_widget_queue_draw(handles)
    }

    private func beginDrag(_ x: Double, _ y: Double) {
        let area = handleFrame
        guard area.width > 1 else { return }
        let px = (x - area.x) / area.width, py = (y - area.y) / area.height
        guard (0...1).contains(px), (0...1).contains(py) else { return }
        held = (FocusPlacement.handle(at: px, py, studio.settings), studio.settings)
        gtk_widget_queue_draw(handles)
    }

    private func moveDrag(_ x: Double, _ y: Double) {
        guard let held, abs(x) + abs(y) >= 2 else { return }
        let area = handleFrame
        studio.place(FocusPlacement.moved(held.handle, from: held.settings, by: x / area.width, y / area.height))
        gtk_widget_queue_draw(handles)
    }

    private func endDrag() {
        guard held != nil else { return }
        held = nil
        studio.place([:], done: true)
    }

    private func drawHandles(_ cr: OpaquePointer, _ width: Double, _ height: Double) {
        guard pointed || held != nil else { return }
        let area = frame(width, height), settings = studio.settings
        guard area.width > 1 else { return }
        if held?.handle == .active {
            let spot = FocusPlacement.spot(.active, settings)
            cairo_set_source_rgba(cr, 1, 1, 1, 0.5)
            if spot.x == 0.5 { cairo_rectangle(cr, area.x + area.width / 2, area.y, 1, area.height) }
            if spot.y == 0.5 { cairo_rectangle(cr, area.x, area.y + area.height / 2, area.width, 1) }
            cairo_fill(cr)
        }
        var shown: [FocusPlacement.Handle] = [.active]
        if FocusPlacement.showsUpcoming(settings) { shown.append(.next) }
        for handle in shown {
            let box = FocusPlacement.box(handle, settings), on = held?.handle == handle
            let x = area.x + box.x * area.width, y = area.y + box.y * area.height
            // A dark line beneath keeps it visible on bright artwork.
            for (line, shade, opacity) in [(on ? 4.0 : 3.0, 0.0, 0.5), (on ? 2.0 : 1.0, 1.0, on ? 1.0 : 0.75)] {
                cairo_rectangle(cr, x, y, box.width * area.width, box.height * area.height)
                cairo_set_line_width(cr, line)
                cairo_set_source_rgba(cr, shade, shade, shade, opacity)
                var dash = [4.0, 3.0]
                cairo_set_dash(cr, &dash, handle == .next && shade == 1 ? 2 : 0, 0)
                cairo_stroke(cr)
            }
        }
    }

    /// The artwork and a sample line in the chosen colours, before there is anything to render.
    private func drawSketch(_ cr: OpaquePointer, _ width: Double, _ height: Double) {
        let settings = studio.settings, ratio = settings["format"]?.text == "portrait" ? 9.0 / 16 : 16.0 / 9
        let w = min(width, height * ratio), h = w / ratio
        guard w > 1, h > 1 else { return }
        cairo_translate(cr, (width - w) / 2, (height - h) / 2)
        cairo_rectangle(cr, 0, 0, w, h)
        cairo_clip(cr)
        cairo_set_source_rgb(cr, 0.05, 0.06, 0.08)
        cairo_paint(cr)
        let path = studio.previewSong?.cover ?? settings["cover"]?.text
        if path != artworkPath {
            if let artwork { g_object_unref(UnsafeMutableRawPointer(artwork)) }
            artwork = path.flatMap { gdk_pixbuf_new_from_file_at_scale($0, 1280, 1280, 1, nil) }
            artworkPath = path
        }
        if let artwork {
            let aw = Double(gdk_pixbuf_get_width(artwork)), ah = Double(gdk_pixbuf_get_height(artwork)), scale = max(w / aw, h / ah)
            cairo_save(cr)
            cairo_translate(cr, (w - aw * scale) / 2, (h - ah * scale) / 2)
            cairo_scale(cr, scale, scale)
            gdk_cairo_set_source_pixbuf(cr, artwork, 0, 0)
            cairo_paint_with_alpha(cr, 0.77)
            cairo_restore(cr)
        }
        if FocusPlacement.isOn(settings) {
            sample("Sing", .active, colour: settings["accent"]?.text ?? "#FFD400", opacity: 1, cr, w, h)
            if FocusPlacement.showsUpcoming(settings) {
                sample("with me", .next, colour: settings["inactive"]?.text ?? "#8A99A8", opacity: settings["focusOpacity"]?.number ?? 0.7, cr, w, h)
            }
            return
        }
        guard let layout = gtk_widget_create_pango_layout(sketch, nil), let font = pango_font_description_new() else { return }
        let factor = ["big": 0.092, "dense": 0.052][settings["sizeMode"]?.text ?? ""] ?? 0.072
        pango_font_description_set_family(font, settings["font"]?.text ?? "Sans")
        pango_font_description_set_weight(font, PANGO_WEIGHT_BOLD)
        pango_font_description_set_absolute_size(font, max(9, min(w, h) * factor * 1.5) * Double(PANGO_SCALE))
        pango_layout_set_font_description(layout, font)
        let accent = settings["accent"]?.text ?? "#FFD400", active = settings["active"]?.text ?? "#FFFFFF"
        pango_layout_set_markup(layout, "<span foreground=\"\(accent)\">Sing</span> <span foreground=\"\(active)\">with me</span>", -1)
        var tw: Int32 = 0, th: Int32 = 0
        pango_layout_get_pixel_size(layout, &tw, &th)
        cairo_move_to(cr, (w - Double(tw)) / 2, settings["lyricPosition"]?.text == "center" ? (h - Double(th)) / 2 : h * 0.87 - Double(th))
        pango_cairo_show_layout(cr, layout)
        pango_font_description_free(font)
        g_object_unref(UnsafeMutableRawPointer(layout))
    }

    /// One Fixed Focus text in the place it will have.
    private func sample(_ text: String, _ handle: FocusPlacement.Handle, colour: String, opacity: Double, _ cr: OpaquePointer, _ w: Double, _ h: Double) {
        guard let layout = gtk_widget_create_pango_layout(sketch, text), let font = pango_font_description_new() else { return }
        let settings = studio.settings, spot = FocusPlacement.spot(handle, settings)
        var size = settings["focusSize"]?.number ?? 0.12
        if handle == .next { size *= settings["focusNextSize"]?.number ?? 0.42 }
        pango_font_description_set_family(font, settings["font"]?.text ?? "Sans")
        pango_font_description_set_weight(font, PANGO_WEIGHT_BOLD)
        pango_font_description_set_absolute_size(font, max(6, min(w, h) * size) * Double(PANGO_SCALE))
        pango_layout_set_font_description(layout, font)
        var tw: Int32 = 0, th: Int32 = 0
        pango_layout_get_pixel_size(layout, &tw, &th)
        let side = settings["focusAlign"]?.text ?? ""
        var left = ["left": 0.0, "right": Double(tw)][side] ?? Double(tw) / 2, top = spot.y * h - Double(th) / 2
        if handle == .active { sampled = (Double(tw), Double(th), Double(pango_layout_get_baseline(layout)) / Double(PANGO_SCALE)) }
        else if FocusPlacement.isBeside(settings) {
            // From the left edge of its box, on the active text's line.
            left = 0
            top = spot.y * h - sampled.height / 2 + sampled.baseline - Double(pango_layout_get_baseline(layout)) / Double(PANGO_SCALE)
        }
        let hex = UInt32(colour.dropFirst(), radix: 16) ?? 0xFFFFFF
        cairo_set_source_rgba(cr, Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255, opacity)
        cairo_move_to(cr, spot.x * w - left, top)
        pango_cairo_show_layout(cr, layout)
        pango_font_description_free(font)
        g_object_unref(UnsafeMutableRawPointer(layout))
    }

    #if PROTOKE_FRONTEND_CHECK
    /// Drags the active text by a share of the picture, as the pointer does.
    func checkDrag(_ dx: Double, _ dy: Double) -> Bool {
        let area = handleFrame, spot = FocusPlacement.spot(.active, studio.settings)
        guard gtk_widget_get_mapped(handles) != 0, area.width > 1 else { return false }
        beginDrag(area.x + spot.x * area.width, area.y + spot.y * area.height)
        moveDrag(dx * area.width, dy * area.height)
        endDrag()
        return true
    }

    func checkSeek(_ value: Double) { gtk_range_set_value(gtkTyped(position), value) }
    #endif
}

func clock(_ seconds: Double) -> String {
    let hundredths = Int((max(0, seconds) * 100).rounded())
    return String(format: "%d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
}

extension LinuxStudio {
    /// Follows the sound. While nothing plays, nothing is drawn.
    func tick() {
        guard let player = playback else { return }
        let before = (player.playing, player.error)
        player.update()
        if player.playing, player.position >= playbackEnd { player.pause() }
        if player.position != cursor {
            cursor = player.position
            if player.playing, !timelineWindow.contains(cursor) { timelineCentre = cursor }
            stageView.moved()
            timeline?.redraw()
        }
        if player.playing || before.0 != player.playing { requestLiveFrame() }
        if before.0 != player.playing || before.1 != player.error { stageView.update() }
        if let error = player.error, before.1 == nil { showError(error) }
    }

    func togglePlayback(word: Bool = false) {
        guard let playback, job?.running != true else { return }
        if playback.playing { playback.pause() } else {
            playbackEnd = .infinity
            if word, let timing {
                playback.seek(to: max(0, timing.start - 0.4))
                playbackEnd = timing.end + 0.5
            } else if playback.position >= duration - 0.02 { playback.seek(to: 0) }
            playback.play()
        }
        stageView.update()
    }

    func scrub(_ time: Double, centre: Bool = false) {
        playback?.pause()
        cursor = min(duration, max(0, time))
        playback?.seek(to: cursor)
        if centre { timelineCentre = cursor }
        stageView.update()
        timeline?.redraw()
        requestLiveFrame(supersede: true)
    }

    /// The song's own sound, or its isolated voice. Keeps the position.
    func replaceAudio() {
        playback = nil
        guard let api, let jobID, track != nil else { return }
        playback = api.media(jobID, trackIndex, vocals ? "vocals" : "audio").flatMap {
            SyncPlayback(url: $0, duration: duration, position: cursor, rate: playbackRate)
        }
        if playback == nil { showError("Install the GStreamer playback and audio effects plugins to hear songs here.") }
        stageView.update()
    }

    var liveLook: StudioSettings { settings.filter { (WorkspaceRules.liveLookKeys + WorkspaceRules.visorKeys).contains($0.key) } }
    var liveDirection: StudioSettings { settings.filter { WorkspaceRules.directionKeys.contains($0.key) } }

    /// The look on screen, for a request about the open song.
    func liveCommand() -> StudioSettings {
        var command = liveLook
        command["renderer"] = settings["renderer"]
        command["automationIntensity"] = .number(liveIntensity)
        return command
    }

    /// Changes one setting, and does only the work it needs. Nothing here analyses a song again.
    func set(_ key: String, _ value: JSONValue?, rebuild: Bool = false) {
        guard settings[key] != value else { return }
        settings[key] = value
        if track != nil {
            switch WorkspaceRules.cost(of: key) {
            case .redraw: schedulePreview()
            case .redirect: scheduleDirection()
            default: break
            }
        } else { stageView.update() }
        if rebuild { onGTK { [weak self] in self?.refresh() } }
    }

    func later(_ milliseconds: Int, _ action: @escaping () -> Void) {
        Task.detached {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            onGTK(action)
        }
    }

    /// Dragging a slider asks for one composition, when it settles.
    /// - force: for a word's time, which is not part of the look.
    func schedulePreview(force: Bool = false) {
        lookRevision += 1
        wantsPreview = wantsPreview || force
        let revision = lookRevision
        later(220) { [weak self] in
            guard let self, revision == lookRevision, wantsPreview || liveLook != appliedLook else { return }
            wantsPreview = false
            refreshPreview()
        }
    }

    private func scheduleDirection() {
        directionRevision += 1
        let revision = directionRevision
        later(200) { [weak self] in if let self, revision == directionRevision, liveDirection != appliedDirection { redirect(regenerate: false) } }
    }

    /// Asks for the composition of the settings now. Requests made meanwhile become one more.
    func refreshPreview() {
        guard let api, var command = trackCommand(), track != nil, job?.running != true else { return }
        if previewBusy { previewQueued = true; return }
        command["position"] = .number(min(max(0, cursor), duration))
        if let focus = track?.focus, let timing, timing.canSave {
            command["word"] = .number(Double(focus.index))
            command["revisit"] = .bool(true)
            command["start"] = .number(timing.start)
            command["end"] = .number(timing.end)
        }
        command.merge(liveCommand()) { _, value in value }
        if command["renderer"] == nil { command["renderer"] = .string("automatic") }
        appliedLook = liveLook
        previewBusy = true
        stageView.update()
        let request = command, about = (jobID, trackIndex)
        quietly({ try await api.request("api/studio/portable-preview", request, as: StudioSettings.self) }) { [weak self] result in
            guard let self else { return }
            previewBusy = false
            let isCurrent = about == (jobID, trackIndex) && track != nil
            switch result {
            case .success(let answer) where isCurrent: install(answer)
            case .failure(let error) where isCurrent:
                previewIssue = error.localizedDescription
                if liveRenderer == nil { previewFallback = "The live preview could not open. \(error.localizedDescription)" }
            default: break
            }
            stageView.update()
            if previewQueued {
                previewQueued = false
                refreshPreview()
            }
        }
    }

    private func install(_ answer: StudioSettings) {
        previewIssue = nil
        if let reason = answer["fallback"]?.text {
            closeLivePreview()
            previewFallback = reason
            return
        }
        guard let binary = answer["executable"]?.text, let recipe = answer["recipe"]?.text,
              let width = answer["width"]?.number, let height = answer["height"]?.number else { return }
        do {
            // The last picture stays until the new composition has drawn one.
            let next = try PreviewRenderer(binary: binary, recipe: recipe)
            liveRenderer?.close()
            liveRenderer = next
            previewFallback = nil
            liveAspect = width / height
            liveWidth = Int(width)
            liveSoftware = answer["software"]?.flag == true
            requestLiveFrame(supersede: true)
        } catch { previewIssue = error.localizedDescription }
    }

    func requestLiveFrame(supersede: Bool = false) {
        guard let renderer = liveRenderer, duration > 0, job?.running != true else { return }
        if supersede { liveRevision += 1 }
        if livePending { return }
        livePending = true
        liveSequence += 1
        let revision = liveRevision
        let limit = liveAspect < 1 ? 1080 : 1920
        let whole = min(limit, liveWidth, max(160, stageView.pixels)), width = previewScale > 0 ? max(160, Int(Double(whole) * previewScale)) : liveSoftware ? min(640, whole) : whole
        let height = max(1, Int((Double(width) / liveAspect).rounded()))
        let time = min(max(0, Int((cursor * 1_000_000).rounded())), max(0, Int((duration * 1_000_000).rounded()) - 1))
        renderer.render(id: liveSequence, time: time, width: width, height: height, intensity: liveIntensity) { [weak self, weak renderer] result in
            guard let self else { return }
            livePending = false
            guard let current = liveRenderer else { return }
            guard current === renderer else { return requestLiveFrame() }
            switch result {
            case .success(let frame):
                liveFrame = frame
                stageView.present(frame)
                if revision != liveRevision { requestLiveFrame() }
            case .failure:
                closeLivePreview()
                previewFallback = "The live preview stopped (PREVIEW.RENDER_FAILED)."
                stageView.update()
                if let api {
                    Task.detached {
                        let _: StudioSettings? = try? await api.request("api/diagnostics/event", ["code": .string("PREVIEW.RENDER_FAILED")])
                    }
                }
            }
        }
    }

    func closeLivePreview() {
        liveRenderer?.close()
        liveRenderer = nil
        liveFrame = nil
        liveRevision += 1
    }

    /// Plans the scenes again from the analysis that is there. `regenerate` takes a new seed.
    func redirect(regenerate: Bool = true, profile: String? = nil) {
        guard let api, var command = trackCommand(), track != nil else {
            guard regenerate else { return }
            settings["director"] = .bool(true)
            settings["directorSeed"] = .number(Double(Int.random(in: 1..<2_147_483_647)))
            directorSummary = "A new arrangement will be made when the song is prepared."
            refresh()
            return
        }
        guard !directing else { return scheduleDirection() }
        let keys = WorkspaceRules.directorKeys + WorkspaceRules.compositionKeys + WorkspaceRules.visorKeys
        let sent = settings
        for key in keys { if let value = sent[key] { command[key] = value } }
        command["regenerate"] = .bool(regenerate)
        if let profile { command["applyProfile"] = .string(profile) }
        directing = true
        appliedDirection = liveDirection
        let request = command, about = (jobID, trackIndex)
        quietly({ try await api.request("api/studio/director", request, as: StudioSettings.self) }) { [weak self] result in
            guard let self else { return }
            directing = false
            guard about == (jobID, trackIndex), track != nil else { return }
            switch result {
            case .success(let answer):
                // A control moved meanwhile keeps its newer value, and asks again by itself.
                for (key, value) in answer["settings"]?.fields ?? [:] where keys.contains(key) && settings[key] == sent[key] {
                    if liveDirection[key] == appliedDirection[key] { appliedDirection[key] = WorkspaceRules.directionKeys.contains(key) ? value : nil }
                    settings[key] = value
                }
                directorSummary = answer["plan"]?.text
                refreshPreview()
            case .failure(let error): directorSummary = error.localizedDescription
            }
            refresh()
        }
    }

    /// A composition or direction chosen a moment ago is planned before the song is saved, exported or left.
    func afterDirection(_ next: @escaping () -> Void) {
        guard track != nil, directing || liveDirection != appliedDirection else { return next() }
        if !directing { redirect(regenerate: false) }
        later(40) { [weak self] in self?.afterDirection(next) }
    }

    func selectDirectorProfile(_ name: String) {
        WorkspaceRules.applyDirectorProfile(name, to: &settings)
        if track != nil { redirect(regenerate: false, profile: name) }
        onGTK { [weak self] in self?.refresh() }
    }

    func replaceArtwork(_ path: String?) {
        guard let api, var command = trackCommand() else { return }
        command["cover"] = path.map(JSONValue.string) ?? .null
        let request = command
        run({ try await api.request("api/studio/artwork", request, as: StudioSettings.self) }) { [weak self] answer in
            self?.directorSummary = answer["plan"]?.text
            self?.refreshPreview()
        }
    }

    func renderProofClip() {
        guard let api, let jobID, var command = trackCommand(), track != nil else { return }
        playback?.pause()
        command["position"] = .number(min(cursor, max(0, duration - 0.001)))
        command.merge(liveCommand()) { _, value in value }
        command["portableFallback"] = .bool(previewFallback != nil)
        let request = command
        run({ try await api.request("api/studio/clip", request, as: StudioSettings.self) }) { [weak self] _ in
            guard let self else { return }
            openURL(api.media(jobID, trackIndex, "preview", version: UUID().uuidString))
        }
    }

    func toggleFocus() {
        focused.toggle()
        if focused { gtk_window_fullscreen(gtkTyped(window)) } else { gtk_window_unfullscreen(gtkTyped(window)) }
        visible(inspector, !focused)
        visible(lower, !focused && stage != .studio)
        stageView.update()
    }
}
