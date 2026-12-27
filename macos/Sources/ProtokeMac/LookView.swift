import AppKit
import SwiftUI
import ProtokeCore

/// Studio: everything about how the video looks, beside the permanent
/// preview. Before preparation these settings travel with Prepare; after it
/// they update the preview from the cached analysis.
struct StudioInspector: View {
    @Bindable var studio: StudioModel
    /// Interface state only. It is never written into a project.
    @AppStorage("studioInspectorTab") private var tab = StudioTab.look
    @State private var askForStrobe = false
    @State private var showAutomation = false
    @State private var moreLyrics = false
    @State private var directionDetails = false

    enum StudioTab: String, CaseIterable, Identifiable {
        case look, direction, character, effects
        var id: String { rawValue }
        var title: String {
            switch self { case .look: "Look"; case .direction: "Direction"; case .character: "Character"; case .effects: "Effects" }
        }
    }

    private var mode: String { studio.settings["compositionMode"]?.text ?? "auto" }
    private var characterApplies: Bool {
        mode == "protogen" || mode == "hybrid" || mode == "legacy" || (mode == "auto" && studio.songs.contains(where: \.face))
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Studio section", selection: $tab) {
                ForEach(StudioTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
            Form {
                switch tab {
                case .look: look
                case .direction: direction
                case .character: character
                case .effects: effects
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .disabled(studio.job?.running == true)
        .onChange(of: studio.liveLook) { studio.applyLookChange() }
        .onChange(of: studio.liveDirection) { studio.applyDirectionChange() }
        .task {
            await studio.loadFacePresets()
            if studio.stats == nil { await studio.loadStats() }
        }
        .confirmationDialog("Enable Extreme Strobe?", isPresented: $askForStrobe, titleVisibility: .visible) {
            Button("Enable Extreme Strobe", role: .destructive) { studio.settings["extremeMode"] = .bool(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Rapid full-frame flashes can trigger seizures. Warn viewers before sharing an export.")
        }
        .popover(isPresented: $showAutomation, arrowEdge: .leading) {
            AutomationEditor(studio: studio, position: studio.cursor)
        }
    }

    // MARK: Look: composition and lyrics

    private var focused: Bool { FocusPlacement.isOn(studio.settings) }

    @ViewBuilder private var look: some View {
        Section {
            Picker("Composition", selection: studio.text("compositionMode", fallback: "auto")) {
                Text("Automatic").tag("auto")
                Text("Artwork").tag("artwork")
                Text("Protogen").tag("protogen")
                Text("Hybrid").tag("hybrid")
                if mode == "legacy" { Text("Saved layout").tag("legacy") }
            }
            Text(modeNote).font(.caption).foregroundStyle(.secondary)
            if mode != "protogen" && mode != "legacy" {
                Picker("Artwork framing", selection: studio.text("artworkFraming", fallback: "auto")) {
                    Text("Automatic").tag("auto")
                    Text("Cover").tag("cover")
                    Text("Fit").tag("fit")
                }
            }
        } header: { Text("Composition") }
        Section {
            Picker("Display", selection: studio.text("lyricDisplay", fallback: "lines")) {
                Text("Lines").tag("lines")
                Text("Fixed Focus").tag("focus")
            }
            if !focused {
                Picker("Visible lines", selection: studio.integer("lineCount", fallback: 2)) {
                    Text("One").tag(1)
                    Text("Two").tag(2)
                    Text("Three").tag(3)
                    Text("Four").tag(4)
                    Text("Five").tag(5)
                }
            }
            Picker("Typeface", selection: studio.text("font")) {
                let fonts = studio.defaults["fonts"]?.array?.compactMap(\.text) ?? []
                let current = studio.settings["font"]?.text ?? ""
                if !current.isEmpty && !fonts.contains(current) { Text(current).tag(current) }
                ForEach(fonts, id: \.self) { Text($0).tag($0) }
            }
            if focused { FocusControls(studio: studio) } else {
                Picker("Size", selection: studio.text("sizeMode", fallback: "default")) {
                    Text("Large").tag("big")
                    Text("Standard").tag("default")
                    Text("Compact").tag("dense")
                }
                Picker("Position", selection: studio.text("lyricPosition", fallback: "lower")) {
                    Text("Lower third").tag("lower")
                    Text("Centre").tag("center")
                }
            }
            if let track = studio.track { HighlightControl(studio: studio, track: track) }
            ColorPicker("Highlight colour", selection: studio.swatch("accent"), supportsOpacity: false).disabled(directed)
            if directed {
                Text("Auto Director chooses the lyric colours to suit the artwork. Turn it off in the Direction tab to set your own.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("More lyric options", isExpanded: $moreLyrics) {
                Picker("Colour theme", selection: Binding(get: { studio.settings["lyricPalette"]?.text ?? "custom" },
                                                          set: { studio.selectPalette($0) })) {
                    ForEach(StudioPalette.names, id: \.self) { Text($0.capitalized).tag($0) }
                }.disabled(directed)
                ColorPicker(focused ? "Lingering text" : "Active line", selection: studio.swatch("active"), supportsOpacity: false).disabled(directed)
                ColorPicker(focused ? "Upcoming text" : "Inactive lines", selection: studio.swatch("inactive"), supportsOpacity: false).disabled(directed)
                Toggle(focused ? "Vary the highlight by line" : "Vary the active line colour", isOn: Binding(
                    get: { !(studio.settings["activeColors"]?.array?.isEmpty ?? true) },
                    set: { studio.updateSwatches(random: $0) })).disabled(directed)
                if !focused {
                    Picker("Spacing", selection: studio.text("spacing", fallback: "normal")) {
                        Text("Tight").tag("tight")
                        Text("Normal").tag("normal")
                        Text("Wide").tag("wide")
                    }
                    Toggle("Smart size", isOn: studio.flag("smartSize"))
                }
                TextField("Custom typeface", text: studio.text("font"))
            }
        } header: { Text("Lyrics") }
        if let presets = studio.stats?.presets, !presets.isEmpty {
            Section {
                Menu("Apply Saved Look") {
                    ForEach(presets) { item in Button(item.name) { studio.applyLook(item.settings) } }
                }
            }
        }
    }

    /// Its palette replaces every lyric colour (`directed_style`).
    private var directed: Bool { studio.settings["director"]?.flag == true }

    private var modeNote: String {
        switch mode {
        case "artwork": "The artwork fills the frame and the lyrics sit over it. No character is added."
        case "protogen": "The face is the subject on black or a dark atmosphere, with the lyrics below."
        case "hybrid": "The artwork and the face share the frame. Place the face in Character."
        case "legacy": "A layout saved before E27. Choose a mode to use the current composition."
        default: "Artwork when the song has artwork; the character joins for songs marked Character in Media."
        }
    }

    // MARK: Direction: Auto Director and artwork treatment

    @ViewBuilder private var direction: some View {
        Section {
            Toggle("Auto Director", isOn: studio.flag("director"))
            if studio.settings["director"]?.flag == true {
                Picker("Profile", selection: Binding(get: { studio.settings["directorProfile"]?.text ?? "cinematic" },
                                                     set: { name in Task { await studio.selectDirectorProfile(name) } })) {
                    Text("Precision Karaoke").tag("precision")
                    Text("Gentle Motion").tag("gentle")
                    Text("Cinematic").tag("cinematic")
                    Text("Electronic").tag("electronic")
                    Text("Party Hard").tag("party")
                }
                Picker("Intensity", selection: studio.text("directorIntensity", fallback: "moderate")) {
                    Text("Low · steady").tag("low")
                    Text("Moderate · musical").tag("moderate")
                    Text("High · energetic").tag("high")
                    Text("Maximum · dense").tag("maximum")
                }
                .help("How dramatic the execution is")
                Picker("Creativity", selection: studio.text("directorCreativity", fallback: "moderate")) {
                    Text("Low · stable picture").tag("low")
                    Text("Moderate · shapes").tag("moderate")
                    Text("High · evolving scenes").tag("high")
                    Text("Maximum · experimental").tag("maximum")
                }
                .help("How adventurous the interpretation is")
                Picker("Aesthetic", selection: studio.text("directorAesthetic", fallback: "elegant")) {
                    Text("Simple").tag("simple")
                    Text("Elegant").tag("elegant")
                    Text("Lovely").tag("lovely")
                    Text("Wild").tag("wild")
                }
                .help("The visual style of the treatment")
                HStack {
                    Button("Regenerate", systemImage: "dice") { Task { await studio.redirect() } }
                        .help("A new seeded arrangement from the same analysis. Nothing is recognised again.")
                    Spacer()
                    if studio.previewLoading { ProgressView().controlSize(.small) }
                }
                Text(studio.directorSummary ?? (studio.isPrepared ? "The arrangement stays with the song until you regenerate it."
                                                : "The arrangement is made when the song is prepared."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Reduced motion", isOn: studio.flag("directorReducedMotion"))
            Toggle("Reduced flashing", isOn: studio.flag("directorReducedFlashing"))
            if studio.settings["director"]?.flag == true {
                DisclosureGroup("Direction details", isExpanded: $directionDetails) {
                    Picker("Lyric pitch movement", selection: studio.text("directorPitch", fallback: "subtle")) {
                        Text("Off").tag("off")
                        Text("Subtle").tag("subtle")
                        Text("Expressive").tag("expressive")
                    }
                    Picker("Artwork treatment", selection: studio.text("directorArtwork", fallback: "protect")) {
                        Text("Protected lighting").tag("protect")
                        Text("Protected depth").tag("depth")
                        Text("Static").tag("static")
                    }
                    Toggle("Keep palette when regenerating", isOn: studio.directorLock("palette"))
                    Toggle("Keep layout when regenerating", isOn: studio.directorLock("layout"))
                    Toggle("Keep character direction when regenerating", isOn: studio.directorLock("character"))
                }
            }
        } header: { Text("Appearance") } footer: {
            Text("Intensity, creativity and aesthetic are independent. Regenerating reuses the analysis and keeps lyric timing exactly.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            LabeledContent("Image") {
                HStack {
                    Button("Replace…") {
                        if let path = FilePicker.choose(FilePicker.images).first { Task { await studio.replaceArtwork(path) } }
                    }
                    .help("Replace the artwork for this song. Timing and analysis are kept.")
                    Button("Procedural") { Task { await studio.replaceArtwork(nil) } }
                        .help("Use a generated background instead of the artwork.")
                }
            }
            .disabled(!studio.isPrepared || studio.working)
            if !studio.isPrepared {
                Text("Choose artwork for a song in Media before preparing.").font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Artwork") }
        Section {
            if studio.isPrepared {
                if studio.gpuProof?.compositor.composition.automationIntensity != nil {
                    AmountSlider(label: "Strength", value: $studio.intensity, range: 0...1.5, percent: true)
                    Button("Edit Modulation Routes…") { showAutomation = true }
                } else {
                    LabeledContent("Preset") {
                        Text(automationPresets.first { $0.0 == studio.settings["automationPreset"]?.text }?.1 ?? "Off")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Picker("Preset", selection: Binding(get: { studio.settings["automationPreset"]?.text ?? "off" },
                                                    set: { studio.selectAutomation($0) })) {
                    ForEach(automationPresets, id: \.0) { key, name in Text(name).tag(key) }
                }
                Toggle("Restore saved song automation", isOn: Binding(
                    get: { !studio.visualOverride }, set: { studio.visualOverride = !$0 }))
            }
        } header: { Text("Musical automation") } footer: {
            Text(studio.isPrepared ? "Routes from stems and musical features to visual layers."
                 : "A musical preset is analysed during preparation.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Character

    @ViewBuilder private var character: some View {
        if !characterApplies {
            Section {
                Text(mode == "artwork" ? "Artwork mode shows the artwork without a character."
                     : "Automatic composition adds the character only to songs marked Character in Media.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Use Protogen") { studio.settings["compositionMode"] = .string("protogen") }
                    Button("Use Hybrid") { studio.settings["compositionMode"] = .string("hybrid") }
                }
            } header: { Text("Character") }
        } else {
            Section {
                Toggle("Show character", isOn: Binding(get: { studio.settings["compositionFace"]?.flag ?? true },
                                                       set: { studio.settings["compositionFace"] = .bool($0) }))
                Picker("Face preset", selection: Binding(get: { studio.settings["faceExpression"]?.text ?? "" },
                                                         set: { studio.applyFacePreset($0) })) {
                    ForEach(studio.facePresets) { Text($0.label).tag($0.name) }
                }
                if !studio.faceMatchesPreset && studio.settings["faceDials"] != nil {
                    Text("Custom dials, edited in the Face Editor.").font(.caption).foregroundStyle(.secondary)
                }
                Picker("Style", selection: studio.text("faceStyle", fallback: "solid")) {
                    ForEach(studio.defaults["faceStyles"]?.array?.compactMap(\.text) ?? ["solid", "matrix"], id: \.self) {
                        Text($0 == "solid" ? "Smooth" : $0.capitalized).tag($0)
                    }
                }
                if studio.settings["faceStyle"]?.text == "matrix" {
                    Picker("Visor", selection: studio.text("faceVisor", fallback: "flat")) {
                        Text("Flat").tag("flat")
                        Text("Curved").tag("curved")
                    }
                    .help("Curved projects the LEDs on an invisible visor surface in the native renderer. Compatibility uses the flat face.")
                }
                AmountSlider(label: "Size", value: studio.number("faceScale", fallback: 0.62), range: 0.2...1.1, percent: true)
                Picker("Position", selection: studio.text("facePlacement", fallback: "upper")) {
                    ForEach(studio.defaults["facePlacements"]?.array?.compactMap(\.text) ?? [], id: \.self) {
                        Text($0.capitalized).tag($0)
                    }
                }
                if mode == "hybrid" {
                    Picker("Side", selection: studio.text("compositionSide", fallback: "auto")) {
                        Text("Automatic").tag("auto")
                        Text("Left").tag("left")
                        Text("Right").tag("right")
                    }
                }
            } header: { Text("Character") }
            Section {
                Picker("Profile", selection: studio.text("visorPerformance", fallback: "classic")) {
                    ForEach(studio.defaults["visorProfiles"]?.array?.compactMap(\.text) ?? ["classic"], id: \.self) {
                        Text($0.capitalized).tag($0)
                    }
                }
                Toggle("Glow", isOn: studio.flag("faceGlow"))
                if studio.settings["visorPerformance"]?.text != "classic" {
                    AmountSlider(label: "Glow response", value: studio.visorDial("glow", fallback: 0.72), percent: true)
                    Toggle("Reduced motion", isOn: studio.visorFlag("reduceMotion", fallback: false))
                }
                Toggle("Follow acoustic events", isOn: studio.flag("faceSound"))
                    .help("Use vocal activity for articulation and light, and musical structure for movement. Lyric timing is unchanged.")
                Button("Regenerate Performance", systemImage: "dice") { Task { await studio.regenerateVisor(position: studio.cursor) } }
                    .disabled(!studio.isPrepared)
            } header: { Text("Performance") } footer: {
                Text("Performance settings never change the face preset.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Face Editor…") { studio.sheet = .face }
                    .help("Geometry dials, colour, LED columns, visor shape and shell, channel strengths and presets")
            }
        }
    }

    // MARK: Effects

    @ViewBuilder private var effects: some View {
        Section {
            Toggle("Frame motion", isOn: studio.motionFlag("frame"))
            if studio.motion["frame"]?.flag == true {
                Picker("Effect", selection: studio.text("partyEffect", fallback: "shuffle")) {
                    ForEach(effectKeys, id: \.self) { key in Text(studio.effects[key]?.text ?? key).tag(key) }
                }
                if studio.settings["partyEffect"]?.text == "shuffle" {
                    ForEach(effectKeys.filter { $0 != "shuffle" }, id: \.self) { key in
                        Toggle(studio.effects[key]?.text ?? key, isOn: effectEnabled(key))
                    }
                }
                Picker("Speed", selection: studio.motionNumber("frameSpeed", fallback: 1)) {
                    Text("½×").tag(0.5)
                    Text("1×").tag(1.0)
                    Text("2×").tag(2.0)
                }
                AmountSlider(label: "Strength", value: studio.motionNumber("frameStrength", fallback: 0.8), percent: true)
            }
            motionChannel("Edge lighting", key: "lights", speed: 0.75, strength: 0.55)
            motionChannel("Hue shifts", key: "hue", speed: 1, strength: 0.65)
        } header: { Text("Motion & light") } footer: {
            Text("The native renderer draws ambient motion, edge lighting and hue. Frame warps and Extreme Strobe export through Compatibility.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Picker("Equaliser", selection: studio.text("waveform", fallback: "off")) {
                Text("Off").tag("off")
                Text("Centred").tag("center")
                Text("Bottom").tag("bottom")
                Text("Right side").tag("side")
            }
            if studio.settings["waveform"]?.text != "off" {
                HStack(spacing: 12) {
                    ForEach(Array(zip(["Peak", "Bass", "Voice", "Melody", "Quiet"], studio.equaliserColours)), id: \.0) { name, colour in
                        Label { Text(name) } icon: { Circle().fill(Color(studioHex: colour)).frame(width: 8, height: 8) }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Equaliser") }
        Section {
            Toggle("Extreme Strobe", isOn: Binding(
                get: { studio.settings["extremeMode"]?.flag == true },
                set: { if $0 { askForStrobe = true } else { studio.settings["extremeMode"] = .bool(false) } }))
                .disabled(studio.isPrepared)
            Text(studio.isPrepared ? "Set before preparing. Rapid full-frame flashes. Seizure risk."
                 : "Rapid full-frame flashes. Seizure risk.")
                .font(.caption).foregroundStyle(.orange)
        } header: { Text("Strobe") }
    }

    private var effectKeys: [String] {
        let order = ["shuffle", "bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch", "vhs"]
        return order.filter { studio.effects[$0] != nil } + studio.effects.keys.filter { !order.contains($0) }.sorted()
    }

    private func effectEnabled(_ key: String) -> Binding<Bool> {
        Binding(get: { studio.motion["enabled"]?.array?.contains(.string(key)) == true }, set: { enabled in
            var selected = studio.motion["enabled"]?.array?.compactMap(\.text) ?? []
            selected.removeAll { $0 == key }
            if enabled { selected.append(key) }
            studio.motion["enabled"] = .strings(effectKeys.filter { selected.contains($0) })
        })
    }

    @ViewBuilder private func motionChannel(_ label: String, key: String, speed: Double, strength: Double) -> some View {
        Toggle(label, isOn: studio.motionFlag(key))
        if studio.motion[key]?.flag == true {
            AmountSlider(label: "Speed", value: studio.motionNumber(key + "Speed", fallback: speed), range: 0.25...2, suffix: "×")
            AmountSlider(label: "Strength", value: studio.motionNumber(key + "Strength", fallback: strength), percent: true)
        }
    }
}

/// Lyric highlighting resolution for the prepared song. Unavailable finer
/// levels fall back in the renderer; the control says which source applies.
struct HighlightControl: View {
    let studio: StudioModel
    let track: Track

    var body: some View {
        if let pilot = track.acousticPilot, pilot.status == "ready" {
            Picker("Highlighting", selection: Binding(get: { pilot.mode ?? "adaptive" },
                                                     set: { mode in Task { await studio.setPresentation(mode) } })) {
                Text("Word").tag("word")
                Text("Syllable").tag("syllable")
                Text("Sound group").tag("sound")
                Text("Automatic adaptive").tag("adaptive")
            }
            if pilot.method == "word-sounds" {
                Text("Experimental sound timing · \(pilot.observations ?? 0) changes inside words")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let count = pilot.observations {
                Text(pilot.protectedProjection == true
                     ? "Experimental pilot · \(count) acoustic occurrences · fresh sound-group timing"
                     : "Experimental pilot · \(count) acoustic occurrences · existing highlighting")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if track.generatedTimeline == true {
            Picker("Highlighting", selection: Binding(get: { track.karaokeMode ?? "adaptive" },
                                                     set: { mode in Task { await studio.setPresentation(mode) } })) {
                ForEach(["adaptive", "phrase", "word", "syllable", "progressive"], id: \.self) { Text($0.capitalized).tag($0) }
            }
        } else {
            LabeledContent("Highlighting") { Text((track.karaokeMode ?? "word").capitalized).foregroundStyle(.secondary) }
        }
        if track.acousticPilot?.status != "ready", let detail = track.acousticPilot?.detail {
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AmountSlider: View {
    let label: String
    @Binding var value: Double
    var range = 0.0...1.0
    var suffix = ""
    var percent = false

    var body: some View {
        HStack {
            Slider(value: $value, in: range) { Text(label).frame(width: 86, alignment: .leading) }
            Text(percent ? value.formatted(.percent.precision(.fractionLength(0)))
                 : value.formatted(.number.precision(.fractionLength(0...2))) + suffix)
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 57, alignment: .trailing)
        }
    }
}

struct CompositionPreview<Overlay: View>: View {
    let studio: StudioModel
    @ViewBuilder let overlay: Overlay

    var body: some View {
        let portrait = studio.settings["format"]?.text == "portrait"
        GeometryReader { available in
            let ratio = portrait ? 9.0 / 16 : 16.0 / 9
            let width = min(available.size.width, available.size.height * ratio)
            let height = width / ratio
            ZStack {
                Color.black
                if let path = studio.previewSong?.cover ?? studio.cover, let cover = NSImage(contentsOfFile: path) {
                    Image(nsImage: cover).resizable().scaledToFill()
                        .frame(width: width, height: height).clipped()
                        .overlay(.black.opacity(0.23))
                }
                overlay
                Group {
                    if FocusPlacement.isOn(studio.settings) { focusSample(width: width, height: height) } else { lyricSample(width: width, height: height) }
                }
                .allowsHitTesting(false)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel("Preview, \(portrait ? "portrait" : "landscape")")
    }

    private func lyricSample(width: CGFloat, height: CGFloat) -> some View {
        let accent = Color(studioHex: studio.settings["accent"]?.text ?? "#FFD400")
        let active = Color(studioHex: studio.settings["active"]?.text ?? "#FFFFFF")
        let font = studio.settings["font"]?.text ?? "Helvetica Neue"
        let size = switch studio.settings["sizeMode"]?.text { case "big": 0.092; case "dense": 0.052; default: 0.072 }
        let centre = studio.settings["lyricPosition"]?.text == "center"
        let parts = sample.split(separator: " ", maxSplits: 1)
        return HStack(spacing: width * 0.016) {
            Text(parts.first.map(String.init) ?? "").foregroundStyle(accent)
            Text(parts.dropFirst().first.map(String.init) ?? "").foregroundStyle(active)
        }
        .font(.custom(font, size: max(9, min(height, width) * size * 1.5))).bold()
        .lineLimit(1).minimumScaleFactor(0.6)
        .padding(.horizontal, width * 0.08)
        .frame(height: height * 0.25)
        .frame(maxHeight: .infinity, alignment: centre ? .center : .bottom)
        .padding(.bottom, centre ? 0 : height * 0.065)
        .shadow(color: .black, radius: 2)
    }

    /// Fixed Focus as it will be laid out, with the first words of the lyrics.
    private func focusSample(width: CGFloat, height: CGFloat) -> some View {
        let settings = studio.settings, words = sample.split(separator: " ").map(String.init), ahead = FocusPlacement.showsUpcoming(settings)
        let size = min(width, height) * (settings["focusSize"]?.number ?? 0.12), small = size * (settings["focusNextSize"]?.number ?? 0.42)
        let font = settings["font"]?.text ?? "Helvetica Neue", stacked = settings["focusFlow"]?.text == "vertical", above = FocusPlacement.spot(.next, settings).y < FocusPlacement.spot(.active, settings).y
        let next = Array(words.dropFirst().prefix(Int(settings["focusCount"]?.number ?? 3)))
        let align: Alignment = switch settings["focusAlign"]?.text { case "left": .leading; case "right": .trailing; default: .center }
        func place(_ text: String, _ size: Double, _ colour: String, _ spot: (x: Double, y: Double), _ shift: Double = 0) -> some View {
            // A frame twice as wide as the picture, its aligned edge on the anchor.
            Text(text).font(.custom(font, size: size)).bold().foregroundStyle(Color(studioHex: colour)).fixedSize()
                .frame(width: width * 2, alignment: align)
                .position(x: width * spot.x + (align == .leading ? width : align == .trailing ? -width : 0), y: height * spot.y + shift)
        }
        /// In its box, on the active text's line: what is hidden is as tall as the active text.
        func follow(_ text: String, _ shift: Double) -> some View {
            let spot = FocusPlacement.spot(.next, settings)
            return HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(" ").font(.custom(font, size: size)).bold().fixedSize().frame(width: 0).hidden()
                Text(text).font(.custom(font, size: small)).bold().foregroundStyle(Color(studioHex: settings["inactive"]?.text ?? "#8A99A8")).fixedSize()
            }
            .frame(width: width * 2, alignment: .leading)
            .position(x: width * spot.x + width, y: height * spot.y + shift)
        }
        return ZStack {
            if ahead, FocusPlacement.isBeside(settings) {
                let step = small * (1.05 + (settings["focusSpacing"]?.number ?? 0.3)) * (above ? -1 : 1)
                ForEach(Array((stacked ? next : [next.joined(separator: "  ")]).enumerated()), id: \.offset) { row, text in follow(text, Double(row) * step) }
                    .opacity(settings["focusOpacity"]?.number ?? 0.7)
            } else if ahead {
                let step = small * (1.05 + (settings["focusSpacing"]?.number ?? 0.3)) * (above ? -1 : 1)
                ForEach(Array((stacked ? next : [next.joined(separator: "  ")]).enumerated()), id: \.offset) { row, text in
                    place(text, small, settings["inactive"]?.text ?? "#8A99A8", FocusPlacement.spot(.next, settings), Double(row) * step)
                }
                .opacity(settings["focusOpacity"]?.number ?? 0.7)
            }
            place(words.first ?? "Sing", size, settings["accent"]?.text ?? "#FFD400", FocusPlacement.spot(.active, settings))
        }
        .frame(width: width, height: height)
        .shadow(color: .black, radius: 2)
    }

    private var sample: String {
        if let path = studio.previewSong?.lyrics,
           let body = try? String(contentsOfFile: path, encoding: .utf8),
           let line = body.split(separator: "\n").first(where: {
               let text = $0.trimmingCharacters(in: .whitespaces)
               return !text.isEmpty && !text.hasPrefix("#") && !text.hasPrefix("[") && !text.hasPrefix("---")
           }) {
            return line.split(separator: " ").prefix(6).joined(separator: " ")
        }
        return "Sing with me"
    }
}

extension StudioModel {
    var equaliserColours: [String] { StudioPalette.equaliserColours(settings) }

    func selectPalette(_ name: String) {
        StudioPalette.select(name, in: &settings)
    }

    func updateSwatches(random: Bool? = nil) {
        StudioPalette.updateSwatches(in: &settings, random: random)
    }

    func toolStatus(_ key: String, fallback: String) -> String {
        let available = defaults[key]?.array?.compactMap(\.fields).first { $0["available"]?.flag == true }
        return available?["label"]?.text.map { "Available · \($0)" } ?? fallback
    }

    /// Only a developer's Python service has the quicker separator, which also finds drums and bass.
    var hasDemucs: Bool {
        defaults["separators"]?.array?.compactMap(\.fields).contains { $0["name"]?.text != "protoke" && $0["available"]?.flag == true } ?? false
    }

    func text(_ key: String, fallback: String = "") -> Binding<String> {
        Binding(get: { self.settings[key]?.text ?? fallback }, set: { self.settings[key] = .string($0) })
    }

    func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { self.settings[key]?.flag ?? false }, set: { self.settings[key] = .bool($0) })
    }

    func integer(_ key: String, fallback: Int) -> Binding<Int> {
        Binding(get: { Int(self.settings[key]?.number ?? Double(fallback)) },
                set: { self.settings[key] = .number(Double($0)) })
    }

    func number(_ key: String, fallback: Double) -> Binding<Double> {
        Binding(get: { self.settings[key]?.number ?? fallback }, set: { self.settings[key] = .number($0) })
    }

    func swatch(_ key: String) -> Binding<Color> {
        Binding(get: { Color(studioHex: self.settings[key]?.text ?? "#FFFFFF") }, set: {
            self.settings[key] = .string($0.studioHex)
            if ["accent", "active", "inactive"].contains(key) {
                self.settings["lyricPalette"] = .string("custom")
                self.updateSwatches()
            }
        })
    }

    func motionNumber(_ key: String, fallback: Double) -> Binding<Double> {
        Binding(get: { self.motion[key]?.number ?? fallback }, set: { self.motion[key] = .number($0) })
    }

    func motionFlag(_ key: String) -> Binding<Bool> {
        Binding(get: { self.motion[key]?.flag ?? false }, set: { self.motion[key] = .bool($0) })
    }
}
