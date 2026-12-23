import SwiftUI
import ProtokeCore

struct FaceSettings: View {
    @Bindable var studio: StudioModel
    @State private var presets: [FacePreset] = []
    @State private var dials: StudioSettings = [:]
    @State private var frames: FaceFrames?
    @State private var editName = ""
    @State private var naming = false
    @State private var issue: String?
    @State private var showShape = false

    private var expression: String { studio.settings["faceExpression"]?.text ?? "" }
    private var style: String { studio.settings["faceStyle"]?.text ?? "solid" }
    private var columns: Int { Int(studio.settings["faceColumns"]?.number ?? 80) }
    private var headMotion: Double { studio.settings["faceMotion"]?.number ?? 1 }
    private var colour: Color {
        let custom = studio.settings["faceColor"]?.text ?? ""
        return Color(studioHex: custom.isEmpty ? studio.settings["accent"]?.text ?? "#FFD400" : custom)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(title: "Face editor", subtitle: "Design the overlay for songs with Face enabled.")
            CompositionPreview(studio: studio) { sample }.frame(height: 186)
            ScrollView {
                VStack(spacing: 12) {
                    StudioCard(title: "Expression & placement") {
                        // An explicit setter closure avoids a Swift 6 IRGen crash.
                        Picker("Expression", selection: Binding(get: { expression }, set: { selectPreset($0) })) {
                            ForEach(presets) { Text($0.label).tag($0.name) }
                        }
                        HStack {
                            Button("Save Face Preset…") { editName = ""; naming = true }
                            if presets.first(where: { $0.name == expression })?.builtin == false {
                                Button("Delete Preset", role: .destructive) {
                                    Task { await saveOrDelete("delete", name: expression) }
                                }
                            }
                        }
                        HStack {
                            option("Placement", key: "facePlacement", catalogue: "facePlacements")
                            option("Style", key: "faceStyle", catalogue: "faceStyles")
                        }
                        if style == "matrix" {
                            Stepper("LED columns · \(columns)", value: studio.integer("faceColumns", fallback: 80), in: 20...160)
                            Picker("Visor surface", selection: studio.text("faceVisor")) {
                                Text("Flat").tag("flat")
                                Text("Curved Matrix").tag("curved")
                            }
                            if studio.settings["faceVisor"]?.text == "curved" {
                                Text("Render Preview shows the curved Metal visor. Compatibility uses the flat face.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Toggle("Show visor shell",isOn:studio.visorFlag("showShell",fallback:false))
                                if studio.settings["visorControls"]?.fields?["showShell"]?.flag == true {
                                    AmountSlider(label:"Shell opacity",value:studio.visorDial("shell",fallback:0.58),range:0...1,percent:true)
                                    AmountSlider(label:"Reflectivity",value:studio.visorDial("reflectivity",fallback:0.32),range:0...1,percent:true)
                                }
                                AmountSlider(label:"Muzzle depth",value:studio.visorDial("muzzleDepth",fallback:0.45),range:0.22...0.72,percent:true)
                                AmountSlider(label:"Horizontal curvature",value:studio.visorDial("curvature",fallback:0.72),range:0.25...1,percent:true)
                                AmountSlider(label:"Vertical curvature",value:studio.visorDial("verticalCurvature",fallback:0.66),range:0.25...1,percent:true)
                            }
                        }
                        Toggle("Follow acoustic events", isOn: studio.flag("faceSound"))
                            .help("Use recognised vocal activity for articulation and LED light, and musical structure for movement when available. Lyric timings stay unchanged.")
                        Toggle("Glow", isOn: studio.flag("faceGlow"))
                        ColorPicker("Face colour", selection: Binding(get: { colour }, set: {
                            studio.settings["faceColor"] = .string($0.studioHex)
                        }), supportsOpacity: false)
                        Button("Use sung-word colour") { studio.settings["faceColor"] = .string("") }
                        AmountSlider(label: "Size", value: studio.number("faceScale", fallback: 0.62), range: 0.2...1.1, percent: true)
                        AmountSlider(label: "Head motion", value: studio.number("faceMotion", fallback: 1), range: 0...2, suffix: "×")
                        AmountSlider(label: "Blink interval", value: studio.number("faceBlink", fallback: 5), range: 2...14, suffix: " s")
                    }
                    StudioCard(title:"Character performance") {
                        option("Profile",key:"visorPerformance",catalogue:"visorProfiles")
                        if studio.settings["visorPerformance"]?.text != "classic" {
                            AmountSlider(label:"Eyes",value:studio.visorDial("eyes",fallback:0.70),range:0...1,percent:true)
                            AmountSlider(label:"Articulation",value:studio.visorDial("articulation",fallback:0.55),range:0...1,percent:true)
                            AmountSlider(label:"Expression",value:studio.visorDial("expression",fallback:0.70),range:0...1,percent:true)
                            AmountSlider(label:"Rhythmic motion",value:studio.visorDial("rhythm",fallback:0.66),range:0...1,percent:true)
                            AmountSlider(label:"Glow response",value:studio.visorDial("glow",fallback:0.72),range:0...1,percent:true)
                            Toggle("Reduced motion",isOn:studio.visorFlag("reduceMotion",fallback:false))
                            Toggle("Reduced flashing",isOn:studio.visorFlag("reduceFlashing",fallback:true))
                            Toggle("Pitch colour",isOn:studio.visorFlag("hue",fallback:false))
                            Button("Regenerate performance") { Task { await studio.regenerateVisor() } }
                            Text("Seed \(Int(studio.settings["visorSeed"]?.number ?? 1729))").font(.caption).monospacedDigit()
                            DisclosureGroup("Acoustic interpretations") {
                                ForEach([("Low resonance","low resonance"),("Narrow tones","narrow tone"),
                                         ("Frication","frication"),("Pitch-register response","register"),
                                         ("Rhythmic pulses","pulses"),("Retrigger light accents","retrigger")],id:\.1) { entry in
                                    Toggle(entry.0,isOn:studio.visorFlag(entry.1,fallback:true))
                                }
                            }
                        }
                    }
                    DisclosureGroup("Advanced shape", isExpanded: $showShape) {
                        VStack(spacing: 12) {
                            dialGroup("Eyes", "eye")
                            dialGroup("Mouth", "mouth")
                            dialGroup("Contours", "face")
                        }
                        .padding(.top, 8)
                    }
                }
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            HStack { Spacer(); Button("Done") { studio.sheet = nil }.keyboardShortcut(.defaultAction) }
        }
        .padding(22).frame(width: 560, height: 680)
        .task { await loadPresets() }
        .task(id: PreviewKey(dials: dials, style: style, columns: columns, motion: headMotion)) {
            do {
                try await Task.sleep(for: .milliseconds(200))
                guard let api = studio.api, !dials.isEmpty else { return }
                let generated: FaceFrames = try await api.request("api/face/preview", [
                    "dials": .object(dials), "style": .string(style),
                    "columns": .number(Double(columns)), "motion": .number(headMotion)
                ])
                if !Task.isCancelled { frames = generated }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
        .alert("Save Face Preset", isPresented: $naming) {
            TextField("Preset name", text: $editName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await saveOrDelete("save", name: editName) } }
        }
    }

    private struct PreviewKey: Equatable {
        let dials: StudioSettings
        let style: String
        let columns: Int
        let motion: Double
    }

    private var sample: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { time in
            Canvas { context, size in
                guard let frames, !frames.frames.isEmpty else { return }
                let frame = frames.frames[Int((time.date.timeIntervalSinceReferenceDate * frames.fps)
                    .truncatingRemainder(dividingBy: Double(frames.frames.count)))]
                let widthFraction = studio.settings["faceScale"]?.number ?? 0.62
                let placement = studio.settings["facePlacement"]?.text ?? "upper"
                let position = studio.defaults["facePlacementRatios"]?.fields?[placement]?.number ?? 0.30
                let scale = min(size.width, size.height * 1.35) * widthFraction / max(1, frames.unit)
                let offset = frame.offset.count == 2 ? frame.offset : [0, 0]
                var transformed = CGAffineTransform(rotationAngle: frame.tilt * .pi / 180)
                transformed = transformed.concatenating(CGAffineTransform(translationX: size.width / 2 + offset[0] * scale,
                                                                                         y: size.height * position + offset[1] * scale))
                for shape in frame.shapes {
                    let points = shape.filter { $0.count == 2 }.map {
                        CGPoint(x: $0[0] * scale, y: $0[1] * scale).applying(transformed)
                    }
                    guard let first = points.first else { continue }
                    var path = Path()
                    path.move(to: first)
                    path.addLines(Array(points.dropFirst()))
                    path.closeSubpath()
                    context.fill(path, with: .color(colour))
                }
            }
        }
        .shadow(color: colour.opacity(studio.settings["faceGlow"]?.flag == true ? 0.85 : 0), radius: 5)
        .accessibilityLabel("Animated face preview")
    }

    private func option(_ title: String, key: String, catalogue: String) -> some View {
        Picker(title, selection: studio.text(key)) {
            ForEach(studio.defaults[catalogue]?.array?.compactMap(\.text) ?? [], id: \.self) { Text($0.capitalized).tag($0) }
        }
    }

    private func dialGroup(_ title: String, _ group: String) -> some View {
        let limits = studio.defaults["faceDials"]?.fields?[group]?.fields ?? [:]
        return StudioCard(title: title) {
            ForEach(limits.keys.sorted().filter { $0 != "motion" }, id: \.self) { key in
                if let values = limits[key]?.array?.compactMap(\.number), values.count == 2 {
                    AmountSlider(label: key.capitalized, value: dial(key, group: group), range: values[0]...values[1])
                }
            }
        }
    }

    private func dial(_ key: String, group: String) -> Binding<Double> {
        Binding(get: {
            (group == "face" ? dials[key] : dials[group]?.fields?[key])?.number ?? 0
        }, set: { value in
            if group == "face" { dials[key] = .number(value) }
            else {
                var fields = dials[group]?.fields ?? [:]
                fields[key] = .number(value)
                dials[group] = .object(fields)
            }
            studio.settings["faceDials"] = .object(dials)
        })
    }

    private func loadPresets() async {
        guard let api = studio.api else { return }
        do {
            let list: FaceCatalogue = try await api.request("api/face/presets", [:])
            presets = list.presets
            dials = studio.settings["faceDials"]?.fields ?? presets.first { $0.name == expression }?.dials ?? [:]
        } catch { issue = error.localizedDescription }
    }

    private func selectPreset(_ name: String) {
        guard let preset = presets.first(where: { $0.name == name }) else { return }
        studio.settings["faceExpression"] = .string(name)
        dials = preset.dials
        if let motion = dials["motion"] { studio.settings["faceMotion"] = motion }
        studio.settings["faceDials"] = .object(dials)
    }

    private func saveOrDelete(_ action: String, name: String) async {
        guard let api = studio.api else { return }
        do {
            var values = dials
            values["motion"] = .number(headMotion)
            let list: FaceCatalogue = try await api.request("api/face/\(action)", ["name": .string(name), "dials": .object(values)])
            presets = list.presets
            if action == "save" { selectPreset(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))) }
            else if expression == name, let first = presets.first { selectPreset(first.name) }
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}
