import AppKit
import SwiftUI
import ProtokeCore

struct LookView: View {
    @Bindable var studio: StudioModel
    @State private var section = "Lyrics"
    @State private var askForStrobe = false
    @State private var askToAuditionStrobe = false
    @State private var previewStart = 0.0

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                PageHeading(title: "Shape the video", subtitle: "Set a shared look for this queue.")
                HStack(spacing: 16) {
                    CompositionPreview(studio: studio) { Color.clear }.frame(width: 214, height: 118)
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Preview song", selection: Binding(
                            get: { studio.previewSong?.id ?? "" },
                            set: { studio.previewSongID = $0 }
                        )) {
                            ForEach(studio.songs) { song in Text(song.name).tag(song.id) }
                        }
                        .frame(maxWidth: 325)
                        if let preset = studio.stats?.presets, !preset.isEmpty {
                            Menu("Apply Preset") {
                                ForEach(preset) { item in Button(item.name) { studio.applyLook(item.settings) } }
                            }
                            .disabled(!studio.canEditFiles)
                        }
                        if section != "Motion & Light" { Text("Frame and lyric placement preview").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                Picker("Look section", selection: $section) {
                    ForEach(["Lyrics", "Motion & Light", "Face & Audio"], id: \.self) { Text($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if !studio.canEditFiles {
                        Label("This queue already uses a prepared look. Edit Look to process it again.",
                              systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                    Group {
                        switch section {
                        case "Motion & Light": motion
                        case "Face & Audio": face
                        default: lyrics
                        }
                    }
                    .disabled(!studio.canEditFiles)
                    if studio.fileIssueCount > 0 {
                        HStack {
                            Label("Resolve missing files before processing.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Button("Open Files") { studio.changeStep(.files) }
                        }
                    }
                    if !studio.ffmpeg, let hint = studio.defaults["ffmpegHint"]?.text {
                        Label(hint, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
        .task { if studio.stats == nil { await studio.loadStats() } }
        .confirmationDialog("Preview Extreme Strobe?", isPresented: $askToAuditionStrobe, titleVisibility: .visible) {
            Button("Play With Strobe", role: .destructive) { Task { await studio.previewLook(position: previewStart, includeStrobe: true) } }
            Button("Play Without Strobe") { Task { await studio.previewLook(position: previewStart) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Rapid full-frame flashes can trigger seizures.") }
        .confirmationDialog("Enable Extreme Strobe?", isPresented: $askForStrobe, titleVisibility: .visible) {
            Button("Enable Extreme Strobe", role: .destructive) { studio.settings["extremeMode"] = .bool(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Rapid full-frame flashes can trigger seizures. Warn viewers before sharing an export.")
        }
    }

    private var lyrics: some View {
        VStack(spacing: 15) {
            StudioCard(title: "Format & typography") {
                HStack {
                    picker("Format", key: "format", choices: [("landscape", "Landscape"), ("portrait", "Portrait")])
                    picker("Size", key: "sizeMode", choices: [("big", "Large"), ("default", "Standard"), ("dense", "Compact")])
                }
                HStack {
                    TextField("Typeface", text: studio.text("font"))
                    Menu("Fonts") {
                        ForEach(studio.defaults["fonts"]?.array?.compactMap(\.text) ?? [], id: \.self) { font in
                            Button(font) { studio.settings["font"] = .string(font) }
                        }
                    }
                }
                HStack {
                    picker("Spacing", key: "spacing", choices: [("tight", "Tight"), ("normal", "Normal"), ("wide", "Wide")])
                    picker("Placement", key: "lyricPosition", choices: [("lower", "Lower third"), ("center", "Centre")])
                }
                HStack {
                    Stepper("Visible lines · \(Int(studio.settings["lineCount"]?.number ?? 5))",
                            value: studio.integer("lineCount", fallback: 5), in: 1...5)
                    Toggle("Smart size", isOn: studio.flag("smartSize"))
                }
            }
            StudioCard(title: "Lyric colours") {
                Picker("Theme", selection: Binding(get: { studio.settings["lyricPalette"]?.text ?? "custom" },
                                                   set: { studio.selectPalette($0) })) {
                    ForEach(StudioPalette.names, id: \.self) { Text($0.capitalized).tag($0) }
                }
                HStack(spacing: 22) {
                    ColorPicker("Sung word", selection: studio.swatch("accent"), supportsOpacity: false)
                    ColorPicker("Active line", selection: studio.swatch("active"), supportsOpacity: false)
                    ColorPicker("Inactive lines", selection: studio.swatch("inactive"), supportsOpacity: false)
                }
                Toggle("Randomise active line colour", isOn: Binding(
                    get: { !(studio.settings["activeColors"]?.array?.isEmpty ?? true) },
                    set: { studio.updateSwatches(random: $0) }
                ))
            }
        }
    }

    private var direction: some View {
        StudioCard(title: "Creative direction") {
            Toggle("Direct the video automatically", isOn: studio.flag("director"))
            if studio.settings["director"]?.flag == true {
                picker("Intensity", key: "directorIntensity", choices: [
                    ("low", "Low · steady, readable karaoke"), ("moderate", "Moderate · musical movement"),
                    ("high", "High · energetic, stem-driven"), ("maximum", "Maximum · densely choreographed")])
                picker("Creativity", key: "directorCreativity", choices: [
                    ("low", "Low · lyrics over a stable picture"), ("moderate", "Moderate · shapes and transitions"),
                    ("high", "High · evolving scenes and lyric themes"), ("maximum", "Maximum · experimental")])
                picker("Aesthetic", key: "directorAesthetic", choices: [
                    ("simple", "Simple"), ("elegant", "Elegant"), ("lovely", "Lovely"), ("wild", "Wild")])
                Toggle("Reduced motion", isOn: studio.flag("directorReducedMotion"))
                HStack(alignment: .firstTextBaseline) {
                    Button("Auto") { Task { await studio.redirect() } }
                        .help("Make a different arrangement from the same analysis")
                        .disabled(studio.working)
                    Text(studio.directorSummary ?? "The arrangement is kept with the song until you press Auto.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("While on, the director replaces the background, Party motion and musical automation below. Preview and export use the same arrangement. Flashes stay under three per second.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var motion: some View {
        VStack(spacing: 15) {
            direction
            StudioCard(title: "Musical automation") {
                Picker("Preset", selection: Binding(get: { studio.settings["automationPreset"]?.text ?? "off" },
                                                      set: studio.selectAutomation)) {
                    ForEach(automationPresets, id: \.0) { key, name in Text(name).tag(key) }
                }
                Toggle("Restore saved song automation when available", isOn: Binding(
                    get: { !studio.visualOverride }, set: { studio.visualOverride = !$0 }))
                    .controlSize(.small)
                if studio.settings["automationPreset"]?.text != "off" {
                    picker("Stem sources", key: "stemMode", choices: [("automatic", "Automatic · discover supplied stems"),
                           ("master", "Master only"), ("supplied", "Supplied stems"),
                           ("two-stem", "Separate vocals and accompaniment"),
                           ("multi-stem", "Separate vocals, drums, bass and other")])
                    picker("Analysis", key: "acousticQuality",
                           choices: [("standard", "Standard · 20 ms"), ("detailed", "Detailed · 10 ms")])
                    Text("Open Composition Preview after preparation to play the result and edit routes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            StudioCard(title: "") {
                HStack {
                    Label("Preview from", systemImage: "play.rectangle")
                    TextField("Seconds into the song", value: $previewStart, format: .number)
                        .frame(width: 65).accessibilityLabel("Preview start in seconds")
                    Text("s").foregroundStyle(.secondary)
                    Spacer()
                    Button("Audition Effects") {
                        if studio.settings["extremeMode"]?.flag == true { askToAuditionStrobe = true }
                        else { Task { await studio.previewLook(position: previewStart) } }
                    }
                    .disabled(studio.settings["automationPreset"]?.text != "off" || studio.working || !studio.ffmpeg || studio.previewSong.map { studio.fileIssue($0) != nil } != false)
                }
            }
            StudioCard(title: "") {
                Toggle("Frame motion", isOn: studio.motionFlag("frame")).font(.headline)
                if studio.motion["frame"]?.flag == true {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Effect", selection: studio.text("partyEffect", fallback: "shuffle")) {
                        ForEach(effectKeys, id: \.self) { key in Text(studio.effects[key]?.text ?? key).tag(key) }
                    }
                    if studio.settings["partyEffect"]?.text == "shuffle" {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), alignment: .leading)],
                                  alignment: .leading, spacing: 8) {
                            ForEach(effectKeys.filter { $0 != "shuffle" }, id: \.self) { key in
                                Toggle(studio.effects[key]?.text ?? key, isOn: effectEnabled(key))
                            }
                        }
                        if studio.motion["enabled"]?.array?.isEmpty == true {
                            Text("Choose at least one effect to use Shuffle.").foregroundStyle(.secondary)
                        }
                    }
                    Picker("Speed", selection: studio.motionNumber("frameSpeed", fallback: 1)) {
                        Text("½×").tag(0.5)
                        Text("1×").tag(1.0)
                        Text("2×").tag(2.0)
                    }
                    AmountSlider(label: "Strength", value: studio.motionNumber("frameStrength", fallback: 0.8), percent: true)
                }
                }
            }
            motionChannel("Edge lighting", key: "lights", speed: 0.75, strength: 0.55)
            motionChannel("Hue shifts", key: "hue", speed: 1, strength: 0.65)
            StudioCard(title: "Equaliser & beat") {
                picker("Equaliser", key: "waveform", choices: [("off", "Off"), ("center", "Centred & mirrored"),
                                                               ("bottom", "Bottom"), ("side", "Right side")])
                HStack(spacing: 15) {
                    ForEach(Array(zip(["Peak", "Bass", "Voice", "Melody", "Quiet"], studio.equaliserColours)),
                            id: \.0) { name, colour in
                        Label { Text(name) } icon: { Circle().fill(Color(studioHex: colour)).frame(width: 8, height: 8) }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                Toggle("Detect BPM automatically", isOn: Binding(
                    get: { (studio.settings["bpm"]?.number ?? 0) == 0 },
                    set: { studio.settings["bpm"] = .number($0 ? 0 : 120) }
                ))
                if (studio.settings["bpm"]?.number ?? 0) > 0 {
                    Stepper("Tempo · \(Int(studio.settings["bpm"]?.number ?? 120)) BPM",
                            value: studio.integer("bpm", fallback: 120), in: 40...240)
                }
            }
            StudioCard(title: "Extreme Strobe") {
                Toggle("Enable Extreme Strobe", isOn: Binding(
                    get: { studio.settings["extremeMode"]?.flag == true },
                    set: { if $0 { askForStrobe = true } else { studio.settings["extremeMode"] = .bool(false) } }
                ))
                Text("Rapid full-frame flashes. Seizure risk.").font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private var face: some View {
        VStack(spacing: 15) {
            StudioCard(title: "Face overlay") {
                HStack {
                    Text("Face-enabled songs use the face in place of the equaliser.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Edit Face…") { studio.sheet = .face }
                }
                Toggle("Use voice-reactive mouth during untimed lyrics", isOn: studio.flag("faceVocals"))
            }
            StudioCard(title: "Vocal separation") {
                Toggle("Separate vocals before matching", isOn: studio.flag("separateVocals"))
                VStack(alignment: .leading, spacing: 10) {
                    picker("Quality", key: "separationQuality",
                           choices: [("fast", "Fast · Demucs"), ("smooth", "Smooth · MDX-Net")])
                    Toggle("Keep the isolated vocal beside the song", isOn: studio.flag("keepVocalStem"))
                    Text(studio.toolStatus("separators", fallback: "No vocal separator is available. The original mix will be used."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(studio.settings["separateVocals"]?.flag != true)
            }
        }
    }

    private var effectKeys: [String] {
        let order = ["shuffle", "bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch", "vhs"]
        return order.filter { studio.effects[$0] != nil } + studio.effects.keys.filter { !order.contains($0) }.sorted()
    }

    private func picker(_ label: String, key: String, choices: [(String, String)]) -> some View {
        Picker(label, selection: studio.text(key, fallback: choices[0].0)) {
            ForEach(choices, id: \.0) { key, name in Text(name).tag(key) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func effectEnabled(_ key: String) -> Binding<Bool> {
        Binding(get: { studio.motion["enabled"]?.array?.contains(.string(key)) == true }, set: { enabled in
            var selected = studio.motion["enabled"]?.array?.compactMap(\.text) ?? []
            selected.removeAll { $0 == key }
            if enabled { selected.append(key) }
            studio.motion["enabled"] = .strings(effectKeys.filter { selected.contains($0) })
        })
    }

    private func motionChannel(_ label: String, key: String, speed: Double, strength: Double) -> some View {
        StudioCard(title: "") {
            Toggle(label, isOn: studio.motionFlag(key)).font(.headline)
            if studio.motion[key]?.flag == true {
            VStack {
                AmountSlider(label: "Speed", value: studio.motionNumber(key + "Speed", fallback: speed), range: 0.25...2, suffix: "×")
                AmountSlider(label: "Strength", value: studio.motionNumber(key + "Strength", fallback: strength), percent: true)
            }
            }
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
                lyricSample(width: width, height: height)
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
