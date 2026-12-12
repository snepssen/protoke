import CGtk
import Foundation
import ProtokeCore

extension LinuxStudio {
    func lyricOptions() -> Widget {
        let options = vertical(10)
        append(options, heading("Format & typography", style: "heading"),
               field("Format", choice("format", [("landscape", "Landscape"), ("portrait", "Portrait")])),
               field("Lyric size", choice("sizeMode", [("default", "Standard"), ("big", "Large"), ("dense", "Compact")])))
        let font = entry(settings["font"]?.text ?? "")
        onSignal(font, "changed") { [weak self] in self?.settings["font"] = .string(value(font)) }
        append(options, field("Typeface", font), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL),
               heading("Lyric colours", style: "heading"))

        var colours: [(String, Widget)] = []
        let themes = StudioPalette.names.map { ($0, $0.capitalized) }
        let theme = menu(themes, selected: settings["lyricPalette"]?.text ?? "custom") { [weak self] palette in
            guard let self else { return }
            StudioPalette.select(palette, in: &settings)
            for (key, control) in colours {
                if let colour = settings[key]?.text { setColour(control, colour) }
            }
        }
        let swatches = horizontal(18)
        for (key, label) in [("accent", "Sung word"), ("active", "Active line"), ("inactive", "Inactive lines")] {
            let control = colourButton(label, settings[key]?.text ?? "#FFFFFF") { [weak self] colour in
                guard let self else { return }
                settings[key] = .string(colour)
                StudioPalette.select("custom", in: &settings)
                gtk_drop_down_set_selected(gtkOpaque(theme), 0)
            }
            colours.append((key, control))
            let swatch = horizontal()
            let title = textLabel(label)
            gtk_label_set_mnemonic_widget(gtkOpaque(title), control)
            append(swatch, title, control)
            append(swatches, swatch)
        }
        append(options, field("Theme", theme), swatches,
               toggle("Randomise active line colour", !(settings["activeColors"]?.array?.isEmpty ?? true)) { [weak self] enabled in
                   guard let self else { return }
                   StudioPalette.updateSwatches(in: &settings, random: enabled)
               })
        return options
    }

    func audioOptions() -> Widget {
        let options = vertical(10)
        let face = vertical(6)
        append(face, heading("Face overlay", style: "heading"),
               textLabel("Face-enabled songs use the face in place of the equaliser.", wrap: true),
               toggle("Use voice-reactive mouth during untimed lyrics", settings["faceVocals"]?.flag == true) { [weak self] enabled in
                   self?.settings["faceVocals"] = .bool(enabled)
               })
        let edit = horizontal()
        append(edit, button("Edit Face…") { [weak self] in
            if let self, let api, editable, !locked { FaceEditor(studio: self, api: api).present() }
        })
        append(face, edit)
        append(options, settingsCard(face), heading("Audio", style: "heading"))
        let engines = defaults["engines"]?.array?.compactMap(\.fields) ?? []
        let available = engines.filter { $0["available"]?.flag == true }
        let engineChoices = [("auto", "Automatic")] + available.compactMap { candidate -> (String, String)? in
            guard let key = candidate["name"]?.text, let name = candidate["label"]?.text else { return nil }
            return (key, name)
        }
        append(options,
               field("Transcription", choice("engine", engineChoices)),
               textLabel(available.first?["label"]?.text.map { "Automatic uses \($0)." } ??
                   "No transcription engine available. Existing timed transcripts can still be reused."),
               toggle("Reuse existing transcripts", settings["reuseJson"]?.flag == true) { [weak self] in
                   self?.settings["reuseJson"] = .bool($0)
               },
               toggle("Separate vocals when available", settings["separateVocals"]?.flag == true) { [weak self] in
                   self?.settings["separateVocals"] = .bool($0)
               })
        return options
    }

    func musicOptions() -> Widget {
        let options = vertical(10)
        let device = gpuCapabilities["ready"]?.flag == true ? gpuCapabilities["renderer"]?.fields : nil
        let status = device.map { ($0["backend"]?.text ?? "") + " · " + ($0["name"]?.text ?? "")
            + ($0["software"]?.flag == true ? " · software Vulkan" : "") }
        let preset = menu([("off", "Off"), ("minimal", "Minimal"), ("cinematic", "Cinematic"),
            ("electronic", "Electronic"), ("industrial", "Industrial"), ("winter", "Winter"),
            ("vocalist", "Expressive vocalist"), ("instrumental", "Instrumental"), ("reduced-motion", "Reduced motion")],
            selected: settings["automationPreset"]?.text ?? "off") { [weak self] value in
                self?.settings["automationPreset"] = .string(value)
                self?.settings.removeValue(forKey: "automationRoutes")
            }
        let intensity = gtk_spin_button_new_with_range(0, 1.5, 0.05)!
        gtk_spin_button_set_digits(gtkOpaque(intensity), 2)
        gtk_spin_button_set_value(gtkOpaque(intensity), settings["automationIntensity"]?.number ?? 1)
        onSignal(intensity, "value-changed") { [weak self] in
            self?.settings["automationIntensity"] = .number(gtk_spin_button_get_value(gtkOpaque(intensity)))
        }
        append(options, field("Renderer", choice("renderer", [("automatic", "Automatic"), ("native", "Native GPU"),
                           ("compatibility", "Compatibility")])),
               textLabel(status ?? gpuCapabilities["problem"]?.text ?? "Compatibility", wrap: true),
               field("Musical preset", preset), field("Stem sources", choice("stemMode", [
                 ("automatic", "Automatic discovery"), ("master", "Master only"), ("supplied", "Use supplied stems"),
                 ("two-stem", "Separate vocals and accompaniment"), ("multi-stem", "Separate vocals, drums, bass and other")])),
               field("Acoustic evidence", choice("acousticQuality", [("standard", "Standard (20 ms)"), ("detailed", "Detailed (10 ms)")])),
               field("Intensity", intensity),
               toggle("Restore saved song automation when available", restoreSongAutomation) { [weak self] in
                   self?.restoreSongAutomation = $0
               }, toggle("Prepare without lyrics", skipRecognition) { [weak self] in self?.skipRecognition = $0 },
               textLabel("Open Render Preview in Sync to see the finished look.", wrap: true))
        return options
    }

    func motionOptions() -> Widget {
        let options = vertical(14)
        let left = vertical(12), right = vertical(12)
        let columns = horizontal(16)
        gtk_box_set_homogeneous(gtkTyped(columns), 1)
        append(left, frameOptions(), beatOptions())
        append(right, lightingOptions("Edge lighting", key: "lights"), lightingOptions("Hue shifts", key: "hue"),
               strobeOptions())
        append(columns, left, right)
        append(options, auditionOptions())
        if settings["motionControls"] == .null, let mode = settings["visualMode"]?.text {
            append(options, textLabel("This look uses \(mode) motion. Editing a channel switches to individual controls.", wrap: true))
        }
        append(options, columns)
        return options
    }

    private var effectChoices: [(key: String, title: String)] {
        let catalogue = defaults["motionOptions"]?.fields ?? [:]
        let order = ["shuffle", "bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch", "vhs"]
        return (order + catalogue.keys.filter { !order.contains($0) }.sorted()).compactMap { key in
            catalogue[key]?.text.map { (key, $0) }
        }
    }

    private var motion: StudioSettings {
        if let configured = settings["motionControls"]?.fields { return configured }
        var fallback = defaults["motionDefaults"]?.fields ?? [:]
        if settings["motionControls"] == .null {
            let mode = settings["visualMode"]?.text
            fallback["frame"] = .bool(mode == "party")
            fallback["lights"] = .bool(mode == "party" || mode == "ambient")
            fallback["hue"] = .bool(mode == "party")
        }
        return fallback
    }

    private func setMotion(_ key: String, _ value: JSONValue) {
        var updated = motion
        updated[key] = value
        settings["motionControls"] = .object(updated)
    }

    private func frameOptions() -> Widget {
        let controls = vertical(10)
        let choices = effectChoices
        if !choices.isEmpty {
            let shuffle = vertical(6)
            let grid = gtk_grid_new()!
            gtk_grid_set_column_spacing(gtkTyped(grid), 16)
            gtk_grid_set_row_spacing(gtkTyped(grid), 2)
            let available = choices.filter { $0.key != "shuffle" }
            let hint = textLabel("Choose at least one effect for Shuffle.", wrap: true)
            let enabled = motion["enabled"]?.array?.compactMap(\.text) ?? []
            gtk_widget_set_visible(hint, enabled.isEmpty ? 1 : 0)
            for (index, effect) in available.enumerated() {
                let check = toggle(effect.title, enabled.contains(effect.key)) { [weak self] isEnabled in
                    guard let self else { return }
                    var selected = Set(motion["enabled"]?.array?.compactMap(\.text) ?? [])
                    if isEnabled { selected.insert(effect.key) }
                    else { selected.remove(effect.key) }
                    setMotion("enabled", .strings(available.map(\.key).filter(selected.contains)))
                    gtk_widget_set_visible(hint, selected.isEmpty ? 1 : 0)
                }
                gtk_grid_attach(gtkTyped(grid), check, Int32(index % 2), Int32(index / 2), 1, 1)
            }
            append(shuffle, heading("Shuffle effects", style: "heading"), grid, hint)
            let effect = settings["partyEffect"]?.text ?? "shuffle"
            gtk_widget_set_visible(shuffle, effect == "shuffle" ? 1 : 0)
            append(controls, field("Effect", menu(choices, selected: effect) { [weak self] key in
                self?.settings["partyEffect"] = .string(key)
                gtk_widget_set_visible(shuffle, key == "shuffle" ? 1 : 0)
            }), shuffle)
        }
        let rates = [("0.5", "0.5×"), ("1.0", "1×"), ("2.0", "2×")]
        append(controls, field("Speed", menu(rates, selected: String(motion["frameSpeed"]?.number ?? 1)) { [weak self] speed in
            if let speed = Double(speed) { self?.setMotion("frameSpeed", .number(speed)) }
        }), motionAmount("Strength", key: "frameStrength", range: 0...1, percent: true))
        return motionChannel("Frame motion", key: "frame", controls: controls)
    }

    private func lightingOptions(_ label: String, key: String) -> Widget {
        let controls = vertical(8)
        append(controls, motionAmount("Speed", key: key + "Speed", range: 0.25...2, percent: false),
               motionAmount("Strength", key: key + "Strength", range: 0...1, percent: true))
        return motionChannel(label, key: key, controls: controls)
    }

    private func motionChannel(_ label: String, key: String, controls: Widget) -> Widget {
        let enabled = motion[key]?.flag == true
        gtk_widget_set_visible(controls, enabled ? 1 : 0)
        let check = toggle(label, enabled) { [weak self] enabled in
            self?.setMotion(key, .bool(enabled))
            gtk_widget_set_visible(controls, enabled ? 1 : 0)
        }
        gtk_widget_add_css_class(check, "heading")
        return settingsCard(check, controls)
    }

    private func motionAmount(_ label: String, key: String, range: ClosedRange<Double>, percent: Bool) -> Widget {
        rangeField(label, value: motion[key]?.number ?? range.lowerBound, range: range,
                   format: { percent ? "\(Int(($0 * 100).rounded()))%" : String(format: "%.2f×", $0) }) { [weak self] value in
            self?.setMotion(key, .number(value))
        }
    }

    private func beatOptions() -> Widget {
        let equaliser = choice("waveform", [("center", "Centred & mirrored"), ("bottom", "Bottom"),
                                          ("side", "Right side"), ("off", "Off")])
        let legend = horizontal(11)
        for (role, colour) in zip(["Peak", "Bass", "Voice", "Melody", "Quiet"], StudioPalette.equaliserColours(settings)) {
            let swatch = textLabel("")
            gtk_label_set_markup(gtkOpaque(swatch), "<span foreground=\"\(colour)\">●</span> \(role)")
            append(legend, swatch)
        }
        let bpm = settings["bpm"]?.number ?? 0
        let input = gtk_spin_button_new_with_range(40, 240, 1)!
        gtk_spin_button_set_value(gtkOpaque(input), bpm > 0 ? bpm : 120)
        let tempo = field("Tempo (BPM)", input)
        gtk_widget_set_visible(tempo, bpm > 0 ? 1 : 0)
        onSignal(input, "value-changed") { [weak self] in
            guard let self, (settings["bpm"]?.number ?? 0) > 0 else { return }
            settings["bpm"] = .number(gtk_spin_button_get_value(gtkOpaque(input)))
        }
        let automatic = toggle("Detect BPM automatically", bpm == 0) { [weak self] enabled in
            self?.settings["bpm"] = .number(enabled ? 0 : gtk_spin_button_get_value(gtkOpaque(input)))
            gtk_widget_set_visible(tempo, enabled ? 0 : 1)
        }
        return settingsCard(heading("Equaliser & beat", style: "heading"), field("Equaliser", equaliser),
                        legend, automatic, tempo)
    }

    private func auditionOptions() -> Widget {
        let options = vertical(8)
        let position = entry(previewPosition)
        gtk_editable_set_width_chars(gtkOpaque(position), 7)
        onSignal(position, "changed") { [weak self] in self?.previewPosition = value(position) }
        let preview = button("Audition Effects", enabled: canAudition) { [weak self] in
            guard let self else { return }
            if settings["extremeMode"]?.flag == true {
                showDialog(window, title: "Preview Extreme Strobe?",
                               text: "Rapid full-frame flashes can trigger seizures.",
                               actions: ["Play Without Strobe", "Play With Strobe"]) { [weak self] index in
                    self?.auditionLook(includeStrobe: index == 1)
                }
            } else {
                auditionLook(includeStrobe: false)
            }
        }
        if songs.count > 1 {
            append(options, field("Preview song", menu(songs.map { ($0.id, $0.name) },
                                                      selected: previewSong?.id ?? "") { [weak self] id in
                guard let self else { return }
                previewSongID = id
                gtk_widget_set_sensitive(preview, canAudition ? 1 : 0)
            }))
        }
        let row = horizontal()
        let label = textLabel("Preview from")
        gtk_label_set_mnemonic_widget(gtkOpaque(label), position)
        append(row, label, position, textLabel("s"), preview)
        append(options, row)
        return options
    }

    private func strobeOptions() -> Widget {
        let active = settings["extremeMode"]?.flag == true
        return settingsCard(heading("Extreme Strobe", style: "heading"),
                        textLabel("Rapid full-frame flashes. Seizure risk.", wrap: true),
                        button(active ? "Disable Extreme Strobe" : "Enable Extreme Strobe…") { [weak self] in
            guard let self else { return }
            if settings["extremeMode"]?.flag == true {
                settings["extremeMode"] = .bool(false)
                refresh()
            } else {
                showDialog(window, title: "Enable Extreme Strobe?",
                               text: "Rapid full-frame flashes can trigger seizures. Warn viewers before sharing an export.",
                               actions: ["Enable Extreme Strobe"]) { [weak self] _ in
                    self?.settings["extremeMode"] = .bool(true)
                    self?.refresh()
                }
            }
        })
    }

    private func choice(_ key: String, _ values: [(key: String, title: String)]) -> Widget {
        menu(values, selected: settings[key]?.text ?? values[0].key) { [weak self] selection in
            self?.settings[key] = .string(selection)
        }
    }
}
