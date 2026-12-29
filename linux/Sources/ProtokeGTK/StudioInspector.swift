import CGtk
import Foundation
import ProtokeCore

/// Studio: everything about how the video looks. Before preparation the settings travel with
/// Prepare; after it they change the preview from the analysis that is there.
extension LinuxStudio {
    private var mode: String { settings["compositionMode"]?.text ?? "auto" }
    private var directed: Bool { settings["director"]?.flag == true }

    func studioInspector() -> Widget {
        let pane = vertical(12)
        append(pane, segmented([("look", "Look"), ("character", "Character"), ("effects", "Effects")],
                               selected: inspectorTab) { [weak self] tab in
            self?.inspectorTab = tab
            self?.refresh()
        })
        switch inspectorTab {
        case "character": add(pane, characterSections())
        case "effects": add(pane, effectSections())
        default: add(pane, lookSections())
        }
        return pane
    }

    // MARK: Look

    private func lookSections() -> [Widget] {
        let note = switch mode {
        case "artwork": "The artwork fills the frame and the lyrics sit over it. No character is added."
        case "protogen": "The face is the subject on black or a dark atmosphere, with the lyrics below."
        case "hybrid": "The artwork and the face share the frame. Place the face in Character."
        case "legacy": "A layout saved before E27. Choose a mode to use the current composition."
        default: "Artwork when the song has artwork; the character joins for songs marked Character in Media."
        }
        var composition = [choice("Composition", "compositionMode", [("auto", "Automatic"), ("artwork", "Artwork"), ("protogen", "Protogen"), ("hybrid", "Hybrid")]
            + (mode == "legacy" ? [("legacy", "Saved layout")] : []), rebuild: true)]
        if mode != "protogen", mode != "legacy" {
            composition.append(choice("Artwork framing", "artworkFraming", [("auto", "Automatic"), ("cover", "Cover"), ("fit", "Fit")]))
        }

        var fonts = defaults["fonts"]?.array?.compactMap(\.text) ?? []
        let font = settings["font"]?.text ?? ""
        if !font.isEmpty, !fonts.contains(font) { fonts.insert(font, at: 0) }
        let custom = entry(font)
        onSignal(custom, "activate") { [weak self] in self?.set("font", .string(value(custom)), rebuild: true) }
        let focus = FocusPlacement.isOn(settings)
        let accent = field("Highlight colour", swatch("Highlight colour", "accent"))
        let colours = [
            field("Colour theme", menu(StudioPalette.names.map { ($0, $0.capitalized) }, selected: settings["lyricPalette"]?.text ?? "custom") { [weak self] name in
                guard let self else { return }
                StudioPalette.select(name, in: &settings)
                recoloured()
            }),
            field(focus ? "Lingering text" : "Active line", swatch(focus ? "Lingering text" : "Active line", "active")),
            field(focus ? "Upcoming text" : "Inactive lines", swatch(focus ? "Upcoming text" : "Inactive lines", "inactive")),
            toggle(focus ? "Vary the highlight by line" : "Vary the active line colour", settings["activeColors"]?.array?.isEmpty == false) { [weak self] on in
                guard let self else { return }
                StudioPalette.updateSwatches(in: &settings, random: on)
                recoloured()
            },
        ]
        for control in [accent] + colours { sensitive(control, !directed) }
        var lyrics = [choice("Display", "lyricDisplay", [("lines", "Lines"), ("focus", "Fixed Focus")], rebuild: true)]
        let typeface = choice("Typeface", "font", fonts.map { ($0, $0) })
        if focus {
            lyrics.append(typeface)
            lyrics += focusControls()
        } else {
            lyrics.append(field("Visible lines", menu([("1", "One"), ("2", "Two"), ("3", "Three"), ("4", "Four"), ("5", "Five")],
                                                      selected: String(Int(settings["lineCount"]?.number ?? 2))) { [weak self] lines in
                self?.set("lineCount", Double(lines).map(JSONValue.number))
            }))
            lyrics.append(typeface)
            lyrics.append(choice("Size", "sizeMode", [("big", "Large"), ("default", "Standard"), ("dense", "Compact")]))
            lyrics.append(choice("Position", "lyricPosition", [("lower", "Lower third"), ("center", "Centre")]))
        }
        if let track { lyrics.append(highlighting(track)) }
        lyrics.append(accent)
        if directed { lyrics.append(ProtokeGTK.note("Auto Director chooses the lyric colours to suit the artwork. Turn it off in Effects to set your own.")) }
        var more = colours
        if !focus {
            more.append(choice("Spacing", "spacing", [("tight", "Tight"), ("normal", "Normal"), ("wide", "Wide")]))
            more.append(flag("Smart size", "smartSize"))
        }
        more.append(field("Custom typeface", custom))
        lyrics.append(group("More lyric options", more))
        var sections = [section("Composition", composition, footer: note), artworkSection(), section("Lyrics", lyrics)]
        if !savedLooks.isEmpty {
            var chosen = 0
            let looks = savedLooks
            sections.append(section("Saved looks", [
                field("Look", menu(looks.indices.map { (String($0), looks[$0].name) }, selected: "0") { chosen = Int($0) ?? 0 }),
                button("Apply Saved Look") { [weak self] in self?.applyLook(looks[chosen].settings) },
            ]))
        }
        return sections
    }

    /// The controls of Fixed Focus: where the active text stands and what is shown beside it.
    private func focusControls() -> [Widget] {
        var controls = [
            hint(amount("Size", "focusSize", 0.12, 0.04...0.4), "One size for the whole song."),
            hint(amount("Box width", "focusWidth", 0.44, 0.1...0.95), "The space kept for the active text. Upcoming text starts after it, whatever the word."),
            note("The longest word has to fit its box. A wider box allows larger text."),
            choice("Alignment", "focusAlign", [("left", "Left"), ("center", "Centre"), ("right", "Right")]),
            amount("Horizontal", "focusX", 0.3, 0.05...0.95),
            amount("Vertical", "focusY", 0.74, 0.05...0.95),
            note("You can also drag the text in the preview."),
        ]
        controls.append(button("Reset Position") { [weak self] in self?.place(FocusPlacement.standard, done: true) })
        let linger = rangeField("Linger", value: settings["focusLinger"]?.number ?? 0, range: 0...2, format: { String(format: "%.1f s", $0) }) { [weak self] in
            self?.set("focusLinger", .number($0))
        }
        controls.append(hint(linger, "How long text stays after its sound ends. The next text always starts on time."))
        controls.append(choice("Upcoming text", "focusAhead", [("none", "None"), ("segments", "Segments"), ("words", "Words")], rebuild: true))
        guard FocusPlacement.showsUpcoming(settings) else { return controls }
        let counts = (1...5).map { (key: String($0), title: String($0)) }
        controls.append(field("How many", menu(counts, selected: String(Int(settings["focusCount"]?.number ?? 3))) { [weak self] count in
            self?.set("focusCount", Double(count).map(JSONValue.number))
        }))
        controls.append(choice("Position", "focusNextPlace", [("right", "Right of the active text"), ("below", "Below the active text")]))
        controls.append(choice("Arrangement", "focusFlow", [("horizontal", "Row"), ("vertical", "Stack")]))
        controls.append(group("Upcoming text style", [
            amount("Size", "focusNextSize", 0.42, 0.2...0.9), amount("Opacity", "focusOpacity", 0.7, 0.1...1), amount("Spacing", "focusSpacing", 0.3, 0...1.5),
            amount("Across", "focusNextX", 0, -0.9...0.9), amount("Down", "focusNextY", 0, -0.9...0.9),
        ]))
        return controls
    }

    /// Puts Fixed Focus lyrics somewhere else. The controls follow once that is done.
    func place(_ places: StudioSettings, done: Bool = false) {
        for (key, value) in places { set(key, value) }
        if done { onGTK { [weak self] in self?.refresh() } }
    }

    private func swatch(_ label: String, _ key: String) -> Widget {
        colourButton(label, settings[key]?.text ?? "#FFFFFF") { [weak self] colour in
            guard let self else { return }
            settings[key] = .string(colour)
            StudioPalette.select("custom", in: &settings)
            recoloured()
        }
    }

    /// A palette changes several settings at once.
    private func recoloured() {
        if track != nil { schedulePreview() }
        onGTK { [weak self] in self?.refresh() }
    }

    // MARK: The director

    private func directorSections() -> [Widget] {
        var appearance = [flag("Auto Director", "director", rebuild: true)]
        if directed {
            appearance += [
                field("Profile", menu([("precision", "Precision Karaoke"), ("gentle", "Gentle Motion"), ("cinematic", "Cinematic"), ("electronic", "Electronic"),
                                       ("party", "Party Hard")], selected: settings["directorProfile"]?.text ?? "cinematic") { [weak self] in self?.selectDirectorProfile($0) }),
                hint(choice("Intensity", "directorIntensity", [("low", "Low · steady"), ("moderate", "Moderate · musical"), ("high", "High · energetic"),
                                                               ("maximum", "Maximum · dense")]), "How dramatic the execution is"),
                hint(choice("Creativity", "directorCreativity", [("low", "Low · stable picture"), ("moderate", "Moderate · shapes"), ("high", "High · evolving scenes"),
                                                                 ("maximum", "Maximum · experimental")]), "How adventurous the interpretation is"),
                hint(choice("Aesthetic", "directorAesthetic", [("simple", "Simple"), ("elegant", "Elegant"), ("lovely", "Lovely"), ("wild", "Wild")]),
                     "The visual style of the treatment"),
                hint(button("Regenerate", enabled: !directing) { [weak self] in self?.redirect() },
                     "A new seeded arrangement from the same analysis. Nothing is recognised again."),
                note(directorSummary ?? WorkspaceRules.arrangementNote(settings, isPrepared: track != nil)),
            ]
        }
        if directed {
            appearance += [flag("Reduced motion", "directorReducedMotion"), flag("Reduced flashing", "directorReducedFlashing")]
            appearance.append(group("Direction details", [
                choice("Lyric pitch", "directorPitch", [("off", "Off"), ("subtle", "Subtle"), ("expressive", "Expressive")]),
                lock("Keep palette when regenerating", "palette"), lock("Keep layout when regenerating", "layout"),
                lock("Keep character direction when regenerating", "character"),
            ]))
        }
        var sections = [section("Auto Director", appearance)]
        if directed, settings["compositionMode"]?.text != "legacy" { sections.append(section("Director's effects", performanceControls())) }
        sections.append(section("", [hint(amount("Absurdity", "directorAbsurdity", 0, 0...1),
                                          "How far past good taste everything goes: the picture bends, figures wobble, ribbons and bars overreach. Lyrics stay where they are.")]))
        return sections
    }

    private func artworkSection() -> Widget {
        let replace = horizontal()
        append(replace, button("Replace Artwork…") { [weak self] in
            guard let self else { return }
            pick(window, title: "Choose artwork", extensions: Self.images) { [weak self] in if let path = $0.first { self?.replaceArtwork(path) } }
        }, hint(button("Procedural") { [weak self] in self?.replaceArtwork(nil) }, "Use a generated background instead of the artwork"))
        sensitive(replace, track != nil)
        return section("Artwork", [replace], footer: track == nil ? "Choose artwork for a song in Media before preparing." : nil)
    }

    /// Only for songs saved with a preset that Auto Director has replaced.
    private func olderAutomationSection() -> [Widget] {
        guard track != nil, olderAutomation, settings["director"]?.flag != true else { return [] }
        return [section("Older musical preset", [button("Remove") { [weak self] in self?.removeOlderAutomation() }],
                        footer: "This song keeps its look until you remove the preset.")]
    }

    private func lock(_ label: String, _ key: String) -> Widget {
        toggle(label, settings["directorLocks"]?.array?.contains(.string(key)) == true) { [weak self] on in
            var locks = Set(self?.settings["directorLocks"]?.array?.compactMap(\.text) ?? [])
            if on { locks.insert(key) } else { locks.remove(key) }
            self?.set("directorLocks", .array(locks.sorted().map(JSONValue.string)))
        }
    }

    private var hasArtwork: Bool { (previewSong?.cover ?? settings["cover"]?.text) != nil }

    /// Changes several settings with one rule, then shows what came of it.
    private func change(_ rule: (inout StudioSettings) -> Void) {
        rule(&settings)
        if track != nil { if liveDirection != appliedDirection { redirect(regenerate: false) } else { schedulePreview() } }
        onGTK { [weak self] in self?.refresh() }
    }

    /// The director's effects: a switch for each, and what can be set about it.
    private func performanceControls() -> [Widget] {
        var rows: [Widget] = []
        for effect in WorkspaceRules.directorEffects(settings, hasArtwork: hasArtwork) {
            let isOn = WorkspaceRules.isOn(effect.id, settings)
            rows.append(hint(toggle(effect.title, isOn) { [weak self] on in self?.change { WorkspaceRules.turn(effect.id, on: on, in: &$0) } }, effect.about))
            guard isOn else { continue }
            var inside = [rangeField(effect.strength, value: WorkspaceRules.amount(of: effect.id, settings), range: 0...2, format: percent) { [weak self] amount in
                guard let self else { return }
                WorkspaceRules.setAmount(amount, of: effect.id, in: &settings)
                set("directorEffects", settings["directorEffects"])
            }]
            if effect.id == "bars" {
                let stems = WorkspaceRules.bankChoices((track?.summary.acousticSources ?? []).map { ($0.id, $0.role) }).map { (key: $0.id, title: $0.title) }
                inside += [
                    hint(amount("Height", "directorBarHeight", 0.48, 0.05...1.5), "How tall the loudest bar wants to be, of the picture's height"),
                    hint(amount("Baseline", "directorBarBaseline", 0.661, 0.05...0.98), "Where the bars stand, from the top of the picture"),
                    hint(amount("Maximum reach", "directorBarReach", 0.351, 0.05...1.5), "No bar goes further than this. Large values let them leave the picture."),
                    choice("Left side", "directorBankLeft", stems), choice("Right side", "directorBankRight", stems),
                ]
            }
            if effect.id == "subjects" { inside.append(choice("Together or apart", "directorSubjects", [("independent", "Each to their own voice"), ("collective", "Together")])) }
            rows.append(group("\(effect.title): settings", inside))
        }
        if !WorkspaceRules.showsArtworkPerformance(settings, hasArtwork: hasArtwork) || settings["compositionMode"]?.text == "hybrid" {
            rows.append(hint(choice("Head movement", "directorDance", [("automatic", "Automatic"), ("infinity", "Figure eight"), ("sway", "Sway"), ("nod", "Nod"), ("still", "Still")]),
                             "On the song's beat. It rests where the beat is unsure. Mouth and eyes stay as they are."))
        }
        if WorkspaceRules.keepsOlderArrangement(settings) {
            rows.append(note("This song keeps an earlier arrangement. Regenerate it to choose its effects one by one."))
        } else if settings["directorArtwork"]?.text == "static" {
            rows += [note("This profile keeps the artwork still."), button("Let the Artwork Move") { [weak self] in self?.change { $0["directorArtwork"] = .string("depth") } }]
        }
        return rows
    }

    // MARK: Character

    private func characterSections() -> [Widget] {
        let applies = ["protogen", "hybrid", "legacy"].contains(mode) || (mode == "auto" && songs.contains(where: \.face))
        guard applies else {
            return [section("Character", [
                button("Use Protogen") { [weak self] in self?.set("compositionMode", .string("protogen"), rebuild: true) },
                button("Use Hybrid") { [weak self] in self?.set("compositionMode", .string("hybrid"), rebuild: true) },
            ], footer: mode == "artwork" ? "Artwork mode shows the artwork without a character."
                : "Automatic composition adds the character only to songs marked Character in Media.")]
        }
        let expression = settings["faceExpression"]?.text ?? ""
        var presets = facePresets.map { (key: $0.name, title: $0.label) }
        if !presets.contains(where: { $0.key == expression }), !expression.isEmpty { presets.insert((expression, "\(expression) · Saved look"), at: 0) }
        var look = [
            toggle("Show character", settings["compositionFace"]?.flag ?? true) { [weak self] in self?.set("compositionFace", .bool($0)) },
            field("Face preset", menu(presets, selected: expression) { [weak self] name in
                guard let self, let preset = facePresets.first(where: { $0.name == name }) else { return }
                WorkspaceRules.applyFacePreset(name: name, dials: preset.dials, to: &settings)
                recoloured()
            }),
            choice("Style", "faceStyle", (defaults["faceStyles"]?.array?.compactMap(\.text) ?? ["solid", "matrix"]).map { ($0, $0 == "solid" ? "Smooth" : $0.capitalized) }, rebuild: true),
        ]
        if let dials = settings["faceDials"]?.fields, facePresets.first(where: { $0.name == expression })?.dials != dials {
            look.insert(note("Custom dials, edited in the Face Editor."), at: 2)
        }
        if settings["faceStyle"]?.text == "matrix" {
            look.append(hint(choice("Visor", "faceVisor", [("flat", "Flat"), ("curved", "Curved")]),
                             "Curved projects the LEDs on an invisible visor surface in the native renderer. Compatibility uses the flat face."))
        }
        look += [amount("Size", "faceScale", 0.62, 0.2...1.1),
                 choice("Position", "facePlacement", (defaults["facePlacements"]?.array?.compactMap(\.text) ?? []).map { ($0, $0.capitalized) })]
        if mode == "hybrid" { look.append(choice("Side", "compositionSide", [("auto", "Automatic"), ("left", "Left"), ("right", "Right")])) }

        var performance = [field("Profile", visorProfileMenu { [weak self] in onGTK { self?.refresh() } }), flag("Glow", "faceGlow")]
        if settings["visorPerformance"]?.text ?? "classic" != "classic" {
            performance += [visorAmount("Glow response", "glow", 0.72), visorFlag("Reduced motion", "reduceMotion", false)]
        }
        performance += [
            hint(flag("Follow acoustic events", "faceSound"), "Use vocal activity for articulation and light, and musical structure for movement. Lyric timing is unchanged."),
            button("Regenerate Performance", enabled: track != nil) { [weak self] in
                self?.set("visorSeed", .number(Double(Int.random(in: 1..<2_147_483_647))))
            },
        ]
        return [section("Character", look), section("Performance", performance, footer: "Performance settings never change the face preset."),
                hint(button("Face Editor…") { [weak self] in
                    if let self, let api, !locked { FaceEditor(studio: self, api: api).present() }
                }, "Geometry dials, colour, LED columns, visor shape and shell, channel strengths and presets")]
    }

    func visorProfileMenu(_ changed: @escaping () -> Void) -> Widget {
        menu((defaults["visorProfiles"]?.array?.compactMap(\.text) ?? ["classic"]).map { ($0, $0.capitalized) },
             selected: settings["visorPerformance"]?.text ?? "classic") { [weak self] profile in
            self?.set("visorPerformance", .string(profile))
            onGTK(changed)
        }
    }

    func visorAmount(_ label: String, _ key: String, _ fallback: Double, _ range: ClosedRange<Double> = 0...1) -> Widget {
        rangeField(label, value: settings["visorControls"]?.fields?[key]?.number ?? fallback, range: range, format: percent) { [weak self] in
            self?.setField("visorControls", key, .number($0))
        }
    }

    func visorFlag(_ label: String, _ key: String, _ fallback: Bool, changed: (() -> Void)? = nil) -> Widget {
        toggle(label, settings["visorControls"]?.fields?[key]?.flag ?? fallback) { [weak self] on in
            self?.setField("visorControls", key, .bool(on))
            if let changed { onGTK(changed) }
        }
    }

    private func setField(_ setting: String, _ key: String, _ value: JSONValue) {
        var fields = settings[setting]?.fields ?? [:]
        fields[key] = value
        set(setting, .object(fields))
    }

    // MARK: Effects

    private var motion: StudioSettings {
        if let configured = settings["motionControls"]?.fields { return configured }
        // A look saved before the channels had their own controls.
        var channels = defaults["motionDefaults"]?.fields ?? [:]
        if settings["motionControls"] == .null {
            let mode = settings["visualMode"]?.text
            channels["frame"] = .bool(mode == "party")
            channels["lights"] = .bool(mode == "party" || mode == "ambient")
            channels["hue"] = .bool(mode == "party")
        }
        return channels
    }

    private func setMotion(_ key: String, _ value: JSONValue, rebuild: Bool = false) {
        var channels = motion
        channels[key] = value
        set("motionControls", .object(channels), rebuild: rebuild)
    }

    private func motionSlider(_ label: String, _ key: String, _ fallback: Double, _ range: ClosedRange<Double> = 0...1, times: Bool = false) -> Widget {
        rangeField(label, value: motion[key]?.number ?? fallback, range: range, format: { times ? String(format: "%.2f×", $0) : percent($0) }) { [weak self] in
            self?.setMotion(key, .number($0))
        }
    }

    private func effectSections() -> [Widget] {
        let names = defaults["motionOptions"]?.fields ?? [:]
        let order = ["shuffle", "bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch", "vhs"]
        let effects = order.filter { names[$0] != nil } + names.keys.filter { !order.contains($0) }.sorted()
        func channel(_ label: String, _ key: String) -> Widget {
            toggle(label, motion[key]?.flag == true) { [weak self] in self?.setMotion(key, .bool($0), rebuild: true) }
        }
        let shows = WorkspaceRules.showsMotion(settings)
        var movement = directed ? [hint(flag("Use with the director", "directorMotion", rebuild: true), "Bends and lights everything behind the character and the lyrics, on top of the director's effects")] : []
        if shows { movement.append(channel("Frame motion", "frame")) }
        if shows, motion["frame"]?.flag == true {
            movement.append(choice("Effect", "partyEffect", effects.map { ($0, names[$0]?.text ?? $0) }, rebuild: true))
            if settings["partyEffect"]?.text == "shuffle" {
                let chosen = Set(motion["enabled"]?.array?.compactMap(\.text) ?? [])
                movement.append(group("In the shuffle", effects.filter { $0 != "shuffle" }.map { effect in
                    toggle(names[effect]?.text ?? effect, chosen.contains(effect)) { [weak self] on in
                        guard let self else { return }
                        var selected = Set(motion["enabled"]?.array?.compactMap(\.text) ?? [])
                        if on { selected.insert(effect) } else { selected.remove(effect) }
                        setMotion("enabled", .strings(effects.filter(selected.contains)))
                    }
                }))
            }
            movement += [field("Speed", menu([("0.5", "½×"), ("1.0", "1×"), ("2.0", "2×")], selected: String(motion["frameSpeed"]?.number ?? 1)) { [weak self] speed in
                if let speed = Double(speed) { self?.setMotion("frameSpeed", .number(speed)) }
            }), motionSlider("Strength", "frameStrength", 0.8)]
        }
        for (label, key, speed, strength) in [("Edge lighting", "lights", 0.75, 0.55), ("Hue shifts", "hue", 1, 0.65)] where shows {
            movement.append(channel(label, key))
            if motion[key]?.flag == true {
                movement += [motionSlider("Speed", key + "Speed", speed, 0.25...2, times: true), motionSlider("Strength", key + "Strength", strength)]
            }
        }
        var equaliser = [choice("Equaliser", "waveform", [("off", "Off"), ("center", "Centred"), ("bottom", "Bottom"), ("side", "Right side")], rebuild: true)]
        if settings["waveform"]?.text ?? "off" != "off" {
            let legend = textLabel("")
            gtk_label_set_markup(gtkOpaque(legend), zip(["Peak", "Bass", "Voice", "Melody", "Quiet"], StudioPalette.equaliserColours(settings)).map {
                "<span foreground=\"\($1)\">●</span> \($0)"
            }.joined(separator: "  "))
            equaliser.append(legend)
        }
        let strobe = WorkspaceRules.isStrobing(settings), standard = motion
        movement += [button(strobe ? "Disable Extreme Strobe" : "Enable Extreme Strobe…") { [weak self] in
            guard let self else { return }
            if strobe { return change { WorkspaceRules.strobe(false, in: &$0, motion: standard) } }
            showDialog(window, title: "Enable Extreme Strobe?", text: "Rapid full-frame flashes can trigger seizures. Warn viewers before sharing an export.",
                       actions: ["Enable Extreme Strobe"]) { [weak self] _ in self?.change { WorkspaceRules.strobe(true, in: &$0, motion: standard) } }
        }, note("Rapid full-frame flashes on every beat, in the preview too. Seizure risk.", warning: true)]
        return directorSections() + [section("Motion & light", movement), section("Equaliser", equaliser)] + olderAutomationSection()
    }
}

extension LinuxStudio {
    /// Takes a retired musical preset out of the open song.
    func removeOlderAutomation() {
        guard let api, let command = trackCommand()?.merging(["preset": .string("off")], uniquingKeysWith: { $1 }) else { return }
        run({ try await api.request("api/studio/automation-switch", command, as: StudioSettings.self) }) { [weak self] _ in
            self?.olderAutomation = false
            self?.refreshPreview()
            self?.refresh()
        }
    }
}
