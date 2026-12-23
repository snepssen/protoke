import CGtk
import Foundation
import ProtokeCore

final class FaceEditor {
    private let studio: LinuxStudio
    private let api: StudioClient
    private let window: Widget
    private let canvas = gtk_drawing_area_new()!
    private let controls = vertical(10)
    private let tabs = horizontal(0)
    private let issue = textLabel("", wrap: true)
    private let artwork: OpaquePointer?
    private var presets: [FacePreset] = []
    private enum Page { case appearance, performance, shape }
    private var page = Page.appearance
    private var working = false
    private var previewTask: Task<Void, Never>?
    private var previewRevision = 0
    private var frames: FaceFrames?
    private var frameIndex = 0

    init(studio: LinuxStudio, api: StudioClient) {
        self.studio = studio
        self.api = api
        window = panelWindow(studio.window, title: "Face editor", width: 790, height: 640)
        if let path = studio.previewSong?.cover ?? studio.settings["cover"]?.text {
            artwork = gdk_pixbuf_new_from_file_at_scale(path, 700, 700, 1, nil)
        } else {
            artwork = nil
        }
    }

    deinit {
        previewTask?.cancel()
        if let artwork { g_object_unref(UnsafeMutableRawPointer(artwork)) }
    }

    private var expression: String { studio.settings["faceExpression"]?.text ?? presets.first?.name ?? "" }
    private var selectedPreset: FacePreset? { presets.first { $0.name == expression } }
    private var dials: StudioSettings {
        studio.settings["faceDials"]?.fields ?? selectedPreset?.dials ?? presets.first?.dials ?? [:]
    }
    private var style: String { studio.settings["faceStyle"]?.text ?? "solid" }
    private var colour: String {
        let custom = studio.settings["faceColor"]?.text ?? ""
        return custom.isEmpty ? studio.settings["accent"]?.text ?? "#FFD400" : custom
    }

    func present() {
        let layout = vertical()
        margin(layout, 16)
        let columns = horizontal(14)
        gtk_widget_set_vexpand(columns, 1)
        let left = vertical(8)
        gtk_widget_set_size_request(left, 290, -1)
        gtk_widget_set_valign(left, GTK_ALIGN_START)
        let portrait = studio.settings["format"]?.text == "portrait"
        gtk_drawing_area_set_content_height(gtkTyped(canvas), portrait ? 292 : 164)
        gtk_widget_set_tooltip_text(canvas, "Animated face preview")
        gtk_widget_add_css_class(issue, "error")
        gtk_widget_set_visible(issue, 0)
        append(left, heading("Animated preview", style: "heading"), canvas, issue)

        let right = vertical(8)
        gtk_widget_set_hexpand(right, 1)
        gtk_widget_add_css_class(tabs, "linked")
        append(right, tabs, scrollPanel(controls))
        append(columns, left, right)

        let window = self.window
        let done = button("Done", primary: true) { gtk_window_close(gtkTyped(window)) }
        gtk_widget_set_halign(done, GTK_ALIGN_END)
        append(layout, heading("Face editor"), note("Performance settings never change the face preset."), columns, done)
        gtk_window_set_child(gtkTyped(window), layout)

        let ref = Unmanaged.passUnretained(self).toOpaque()
        gtk_drawing_area_set_draw_func(gtkTyped(canvas), { _, cr, width, height, data in
            if let cr, let data {
                Unmanaged<FaceEditor>.fromOpaque(data).takeUnretainedValue().draw(cr, width: Double(width), height: Double(height))
            }
        }, ref, nil)
        gtk_widget_add_tick_callback(canvas, { _, clock, data in
            if let clock, let data {
                Unmanaged<FaceEditor>.fromOpaque(data).takeUnretainedValue()
                    .advance(seconds: Double(gdk_frame_clock_get_frame_time(clock)) / 1_000_000)
            }
            return 1
        }, ref, nil)
        presentPanel(window, ownedBy: self)
        loadCatalogue()
    }

    private func showIssue(_ message: String?) {
        gtk_label_set_text(gtkOpaque(issue), message ?? "")
        gtk_widget_set_visible(issue, message == nil ? 0 : 1)
    }

    private func loadCatalogue(action: String = "presets", body: StudioSettings = [:]) {
        guard !working else { return }
        working = true
        showIssue(nil)
        rebuild()
        Task.detached { [weak self, api] in
            let result: Result<FaceCatalogue, Error>
            do { result = .success(try await api.request("api/face/\(action)", body)) }
            catch { result = .failure(error) }
            onGTK { [weak self] in
                guard let self else { return }
                working = false
                switch result {
                case .success(let catalogue):
                    presets = catalogue.presets
                    if action == "save", let name = body["name"]?.text { selectPreset(name) }
                    else if action == "delete", let first = presets.first { selectPreset(first.name) }
                    else { schedulePreview() }
                case .failure(let error): showIssue(error.localizedDescription)
                }
                rebuild()
            }
        }
    }

    private func selectPreset(_ name: String) {
        guard let preset = presets.first(where: { $0.name == name }) else { return }
        studio.set("faceExpression", .string(name))
        studio.set("faceDials", .object(preset.dials))
        if let motion = preset.dials["motion"] { studio.set("faceMotion", motion) }
        schedulePreview()
    }

    private func savePreset(_ name: String) {
        guard !name.isEmpty else { showIssue("Enter a face preset name."); return }
        var saved = dials
        saved["motion"] = studio.settings["faceMotion"] ?? .number(1)
        let body: StudioSettings = ["name": .string(name), "dials": .object(saved)]
        if presets.contains(where: { !$0.builtin && $0.name == name }) {
            showDialog(window, title: "Replace Face Preset?", text: "Save these face settings over “\(name)”?",
                       actions: ["Replace"]) { [weak self] _ in self?.loadCatalogue(action: "save", body: body) }
        } else {
            loadCatalogue(action: "save", body: body)
        }
    }

    private func rebuild() {
        clearBox(tabs)
        clearBox(controls)
        for (title, shape) in [("Appearance", Page.appearance), ("Performance", .performance), ("Advanced shape", .shape)] {
            append(tabs, button(title, primary: page == shape, enabled: !working) { [weak self] in
                guard let self, page != shape else { return }
                page = shape
                rebuild()
            })
        }
        if working {
            append(controls, textLabel("Updating face presets…"))
        } else if presets.isEmpty {
            append(controls, button("Load Face Presets") { [weak self] in self?.loadCatalogue() })
        } else if page == .performance {
            performance()
        } else if page == .shape {
            append(controls, dialGroup("Eyes", group: "eye"), dialGroup("Mouth", group: "mouth"),
                   dialGroup("Contours", group: "face"))
        } else {
            appearance()
        }
    }

    private func appearance() {
        var choices = presets.map { ($0.name, $0.label) }
        if selectedPreset == nil, studio.settings["faceDials"]?.fields != nil, !expression.isEmpty {
            choices.insert((expression, "\(expression) · Render look"), at: 0)
        }
        let expressionPicker = menu(choices, selected: expression) { [weak self] name in
            onGTK { [weak self] in
                self?.selectPreset(name)
                self?.rebuild()
            }
        }
        let actions = horizontal()
        append(actions, button("Save Face Preset…") { [weak self] in
            guard let self else { return }
            askPresetName(window, title: "Save Face Preset") { [weak self] name in self?.savePreset(name) }
        })
        if let preset = selectedPreset, !preset.builtin {
            append(actions, button("Delete Preset…") { [weak self] in
                guard let self else { return }
                showDialog(window, title: "Delete Face Preset?", text: "Remove “\(preset.label)” from saved expressions?",
                           actions: ["Delete"]) { [weak self] _ in
                    self?.loadCatalogue(action: "delete", body: ["name": .string(preset.name)])
                }
            })
        }
        let columns = gtk_spin_button_new_with_range(20, 160, 1)!
        gtk_spin_button_set_value(gtkOpaque(columns), studio.settings["faceColumns"]?.number ?? 36)
        onSignal(columns, "value-changed") { [weak self] in
            guard let self else { return }
            studio.set("faceColumns", .number(gtk_spin_button_get_value(gtkOpaque(columns))))
            schedulePreview()
        }
        let ledDensity = field("LED columns", columns)
        gtk_widget_set_visible(ledDensity, style == "matrix" ? 1 : 0)
        let faceStyle = dropdown(key: "faceStyle", catalogue: "faceStyles") { [weak self] style in
            gtk_widget_set_visible(ledDensity, style == "matrix" ? 1 : 0)
            self?.schedulePreview()
        }
        let faceColour = colourButton("Face colour", colour) { [weak self] hex in
            self?.studio.set("faceColor", .string(hex))
            self?.redrawPreview()
        }
        let colourRow = horizontal()
        append(colourRow, field("Face colour", faceColour), button("Use Sung-word Colour") { [weak self] in
            guard let self else { return }
            studio.set("faceColor", .string(""))
            setColour(faceColour, colour)
            redrawPreview()
        })
        let blink = amount("Blink interval", key: "faceBlink", range: 2...14, fallback: 5,
                           format: { String(format: "%.1f s", $0) })
        gtk_widget_set_tooltip_text(blink, "Time between blinks in exported videos")
        append(controls, field("Expression", expressionPicker), actions,
               field("Placement", dropdown(key: "facePlacement", catalogue: "facePlacements")),
               field("Style", faceStyle), ledDensity, colourRow,
               toggle("Glow", studio.settings["faceGlow"]?.flag == true) { [weak self] enabled in
                   self?.studio.set("faceGlow", .bool(enabled))
                   self?.redrawPreview()
               },
               amount("Size", key: "faceScale", range: 0.2...1.1, fallback: 0.62,
                      format: { "\(Int(($0 * 100).rounded()))%" }),
               amount("Head motion", key: "faceMotion", range: 0...2, fallback: 1,
                      format: { String(format: "%.2f×", $0) }, regeneratesFrames: true),
               blink)
    }

    private func visor(_ label: String, _ key: String, _ fallback: Double, _ range: ClosedRange<Double> = 0...1) -> Widget {
        studio.visorAmount(label, key, fallback, range)
    }

    private func performance() {
        let profile = field("Profile", studio.visorProfileMenu { [weak self] in self?.rebuild() })
        append(controls, profile)
        if studio.settings["visorPerformance"]?.text ?? "classic" != "classic" {
            append(controls, visor("Eyes", "eyes", 0.70), visor("Articulation", "articulation", 0.55), visor("Expression", "expression", 0.70),
                   visor("Rhythmic motion", "rhythm", 0.66), visor("Glow response", "glow", 0.72),
                   studio.visorFlag("Reduced motion", "reduceMotion", false), studio.visorFlag("Reduced flashing", "reduceFlashing", true),
                   studio.visorFlag("Pitch colour", "hue", false))
            append(controls, disclosure("Acoustic interpretations", [
                ("Low resonance", "low resonance"), ("Narrow tones", "narrow tone"), ("Frication", "frication"),
                ("Pitch-register response", "register"), ("Rhythmic pulses", "pulses"), ("Retrigger light accents", "retrigger"),
            ].map { studio.visorFlag($0.0, $0.1, true) }))
        }
        guard style == "matrix", studio.settings["faceVisor"]?.text == "curved" else { return }
        append(controls, heading("Curved visor", style: "heading"),
               visor("Muzzle depth", "muzzleDepth", 0.45, 0.22...0.72), visor("Horizontal curve", "curvature", 0.72, 0.25...1),
               visor("Vertical curve", "verticalCurvature", 0.66, 0.25...1),
               studio.visorFlag("Show visor shell", "showShell", false) { [weak self] in self?.rebuild() })
        if studio.settings["visorControls"]?.fields?["showShell"]?.flag == true {
            append(controls, visor("Shell opacity", "shell", 0.58), visor("Reflectivity", "reflectivity", 0.32))
        }
    }

    private func dropdown(key: String, catalogue: String, onChange: ((String) -> Void)? = nil) -> Widget {
        let choices = studio.defaults[catalogue]?.array?.compactMap(\.text) ?? []
        return menu(choices.map { ($0, $0 == "matrix" ? "LED matrix" : $0.capitalized) },
                    selected: studio.settings[key]?.text ?? "") { [weak self] choice in
            self?.studio.set(key, .string(choice))
            self?.redrawPreview()
            onChange?(choice)
        }
    }

    private func amount(_ label: String, key: String, range: ClosedRange<Double>, fallback: Double,
                        format: @escaping (Double) -> String, regeneratesFrames: Bool = false) -> Widget {
        rangeField(label, value: studio.settings[key]?.number ?? fallback, range: range, format: format) { [weak self] value in
            self?.studio.set(key, .number(value))
            if regeneratesFrames { self?.schedulePreview() }
            else { self?.redrawPreview() }
        }
    }

    private func dialGroup(_ title: String, group: String) -> Widget {
        let content = vertical(8)
        let limits = studio.defaults["faceDials"]?.fields?[group]?.fields ?? [:]
        append(content, heading(title, style: "heading"))
        for key in limits.keys.sorted() where key != "motion" {
            guard let bounds = limits[key]?.array?.compactMap(\.number), bounds.count == 2, bounds[0] < bounds[1] else { continue }
            let fields = group == "face" ? dials : dials[group]?.fields ?? [:]
            append(content, rangeField(key.capitalized, value: fields[key]?.number ?? 0, range: bounds[0]...bounds[1],
                                       format: { String(format: "%.2f", $0) }) { [weak self] value in
                guard let self else { return }
                var updated = dials
                if group == "face" { updated[key] = .number(value) }
                else {
                    var fields = updated[group]?.fields ?? [:]
                    fields[key] = .number(value)
                    updated[group] = .object(fields)
                }
                studio.set("faceDials", .object(updated))
                schedulePreview()
            })
        }
        return settingsCard(content)
    }

    private func schedulePreview() {
        guard !dials.isEmpty else { return }
        previewRevision += 1
        let revision = previewRevision
        let request: StudioSettings = [
            "dials": .object(dials), "style": .string(style),
            "columns": studio.settings["faceColumns"] ?? .number(36),
            "motion": studio.settings["faceMotion"] ?? .number(1)
        ]
        previewTask?.cancel()
        previewTask = Task.detached { [weak self, api] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                let frames: FaceFrames = try await api.request("api/face/preview", request)
                try Task.checkCancellation()
                onGTK { [weak self] in
                    guard let self, revision == previewRevision else { return }
                    self.frames = frames
                    frameIndex = 0
                    showIssue(nil)
                    redrawPreview()
                }
            } catch {
                guard !Task.isCancelled else { return }
                onGTK { [weak self] in
                    guard let self, revision == previewRevision else { return }
                    showIssue(error.localizedDescription)
                }
            }
        }
    }

    private func redrawPreview() { gtk_widget_queue_draw(canvas) }

    private func advance(seconds: Double) {
        guard let frames, !frames.frames.isEmpty else { return }
        let index = Int((seconds * frames.fps).truncatingRemainder(dividingBy: Double(frames.frames.count)))
        if index != frameIndex {
            frameIndex = index
            redrawPreview()
        }
    }

    private func draw(_ cr: OpaquePointer, width: Double, height: Double) {
        let ratio = studio.settings["format"]?.text == "portrait" ? 9.0 / 16 : 16.0 / 9
        let w = min(width, height * ratio)
        let h = w / ratio
        cairo_translate(cr, (width - w) / 2, (height - h) / 2)
        cairo_rectangle(cr, 0, 0, w, h)
        cairo_clip(cr)
        cairo_set_source_rgb(cr, 0.06, 0.07, 0.10)
        cairo_paint(cr)
        if let artwork {
            let aw = Double(gdk_pixbuf_get_width(artwork)), ah = Double(gdk_pixbuf_get_height(artwork))
            let scale = max(w / aw, h / ah)
            cairo_save(cr)
            cairo_translate(cr, (w - aw * scale) / 2, (h - ah * scale) / 2)
            cairo_scale(cr, scale, scale)
            gdk_cairo_set_source_pixbuf(cr, artwork, 0, 0)
            cairo_paint_with_alpha(cr, 0.65)
            cairo_restore(cr)
        }
        guard let frames, frames.frames.indices.contains(frameIndex) else { return }
        let frame = frames.frames[frameIndex]
        let size = studio.settings["faceScale"]?.number ?? 0.62
        let placement = studio.settings["facePlacement"]?.text ?? "upper"
        let y = studio.defaults["facePlacementRatios"]?.fields?[placement]?.number ?? 0.34
        let scale = min(w, h * 1.35) * size / max(1, frames.unit)
        guard scale > 0 else { return }
        let offset = frame.offset.count == 2 ? frame.offset : [0, 0]
        cairo_translate(cr, w / 2 + offset[0] * scale, h * y + offset[1] * scale)
        cairo_rotate(cr, -frame.tilt * .pi / 180)
        cairo_scale(cr, scale, scale)
        for shape in frame.shapes {
            guard let first = shape.first, first.count == 2 else { continue }
            cairo_move_to(cr, first[0], first[1])
            for point in shape.dropFirst() where point.count == 2 { cairo_line_to(cr, point[0], point[1]) }
            cairo_close_path(cr)
        }
        var rgb = GdkRGBA(red: 1, green: 0.83, blue: 0, alpha: 1)
        _ = gdk_rgba_parse(&rgb, colour)
        if studio.settings["faceGlow"]?.flag == true {
            cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
            for (width, opacity) in [(7.0, 0.10), (3.0, 0.26)] {
                cairo_set_line_width(cr, width / scale)
                cairo_set_source_rgba(cr, Double(rgb.red), Double(rgb.green), Double(rgb.blue), opacity)
                cairo_stroke_preserve(cr)
            }
        }
        cairo_set_source_rgb(cr, Double(rgb.red), Double(rgb.green), Double(rgb.blue))
        cairo_fill(cr)
    }
}
