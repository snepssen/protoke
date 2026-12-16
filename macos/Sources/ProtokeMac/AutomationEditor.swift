import SwiftUI
import ProtokeCore

let automationPresets = [
    ("off", "Off"), ("minimal", "Minimal"), ("cinematic", "Cinematic"),
    ("electronic", "Electronic"), ("industrial", "Industrial"), ("winter", "Winter"),
    ("vocalist", "Expressive vocalist"), ("instrumental", "Instrumental"), ("reduced-motion", "Reduced motion")
]

struct AutomationEditor: View {
    let studio: StudioModel
    let position: Double
    @State private var routes: [StudioSettings] = []
    @State private var selection = 0
    @State private var curve: StudioSettings = [:]
    @State private var warnings: [String] = []
    @State private var status = ""
    @State private var ready = false
    @State private var busy = false
    @State private var editResponse = false
    @State private var usingDefaults = false
    @State private var presetName = ""
    private var sources: [AcousticSource] { studio.track?.summary.acousticSources ?? [] }
    private var current: StudioSettings { routes.indices.contains(selection) ? routes[selection] : [:] }
    private var source: AcousticSource? {
        sources.first { $0.id == current["source"]?.text }
        ?? sources.first { $0.role == current["source"]?.text }
        ?? sources.first { $0.id == "master" }
    }
    private let targets: [(String, [String])] = [
        ("image", ["scale", "x", "y", "rotation", "light", "hue", "exposure", "contrast",
                   "saturation", "glow", "distortion", "blur", "vignette"]),
        ("text", ["glow", "opacity", "scale", "x", "y"]),
        ("visor", ["glow", "opacity", "scale", "x", "y", "rotation"]),
        ("particles", ["emission", "opacity", "x", "y", "fall"]),
        ("waveform", ["glow", "opacity"])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Modulation").font(.headline)
                Spacer()
                Button("Add Route") {
                    routes.append(["source": .string("master"), "feature": .string("intensity"),
                                   "layer": .string("image"), "parameter": .string("light"), "amount": .number(0.2)])
                    selection = routes.count - 1
                    usingDefaults = false
                }.disabled(routes.count >= 48 || !ready)
                Button("Remove") {
                    routes.remove(at: selection)
                    selection = max(0, min(selection, routes.count - 1))
                    usingDefaults = false
                }.disabled(current.isEmpty)
            }
            if !sources.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(sources) { stem in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stem.id).font(.caption.weight(.medium))
                                Text(stem.origin.capitalized).font(.caption2).foregroundStyle(.secondary)
                            }
                            .help(stem.file)
                            .padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }
            ForEach(studio.track?.summary.acousticWarnings ?? [], id: \.self) { warning in
                Text(warning).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
            if !routes.isEmpty {
                Picker("Route", selection: $selection) {
                    ForEach(routes.indices, id: \.self) { index in
                        let item = routes[index]
                        Text("\(index + 1). \(item["source"]?.text ?? "") · \(item["feature"]?.text ?? "") → \(item["parameter"]?.text ?? "")")
                            .tag(index)
                    }
                }
                HStack {
                    picker("Source", "source", options: sources.map(\.id))
                    picker("Feature or event", "feature",
                           options: (source?.features ?? []) + (source?.events ?? []).map { "event:" + $0 })
                }
                HStack {
                    picker("Layer", "layer", options: targets.map(\.0))
                    picker("Parameter", "parameter", options: targets.first { $0.0 == current["layer"]?.text }?.1 ?? [])
                    Toggle("Enabled", isOn: toggle("enabled", defaultValue: true)).fixedSize()
                }
                AmountSlider(label: "Strength", value: number("amount", defaultValue: 1), range: -2...2)
                HStack {
                    Button("Inspect Curve") { Task { await inspect() } }
                    Toggle("Response controls", isOn: $editResponse).toggleStyle(.switch).controlSize(.small)
                }
                if editResponse {
                    HStack {
                        picker("Response", "response", options: ["linear", "soft", "exponential", "logarithmic", "compressed"])
                        picker("Combine", "combine", options: ["add", "multiply", "max", "min", "replace"])
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12) {
                        GridRow { field("Attack (s)", "attack", 0.04); field("Release (s)", "release", 0.22)
                                  field("Offset (s)", "offset", 0); field("Threshold", "threshold", 0) }
                        GridRow { field("Input min", "inputMin", 0); field("Input max", "inputMax", 1)
                                  field("Output min", "outputMin", 0); field("Output max", "outputMax", 1) }
                        GridRow { field("Smoothing (s)", "smoothing", 0); field("Hold (s)", "hold", 0.01)
                                  field("Priority", "priority", 0); Toggle("Invert", isOn: toggle("invert")) }
                    }
                }
            }
            if !curve.isEmpty { chart.frame(height: 74) }
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
            ForEach(warnings, id: \.self) { warning in
                Text("Unavailable · \(warning)").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Reset Routes") { Task { await reset() } }
                Spacer()
                Button("Apply to Preview") { Task { await apply(save: false) } }
                Button("Save with Song") { Task { await apply(save: true) } }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(!ready || busy)
            HStack {
                TextField("Custom preset name", text: $presetName)
                Button("Save Preset") { Task { await apply(save: false, name: presetName) } }
                    .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(!ready || busy)
        }
        .padding(14).frame(width: 490)
        .task {
            do {
                let saved = try await studio.automation("automation-state")
                if let custom = saved["automationRoutes"]?.array {
                    routes = custom.compactMap(\.fields)
                } else {
                    let response = try await studio.automation("automation-defaults")
                    routes = response["routes"]?.array?.compactMap(\.fields) ?? []
                    usingDefaults = true
                }
                ready = true
            } catch { status = error.localizedDescription }
        }
        .onChange(of: selection) { _, _ in curve = [:] }
    }

    private func picker(_ label: String, _ key: String, options: [String]) -> some View {
        let value = current[key]?.text ?? options.first ?? ""
        return Picker(label, selection: Binding(get: { value }, set: { update(key, .string($0)) })) {
            if !options.contains(value) { Text(value).tag(value) }
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
    }

    private func update(_ key: String, _ value: JSONValue) {
        guard routes.indices.contains(selection) else { return }
        routes[selection][key] = value
        usingDefaults = false
    }

    private func toggle(_ key: String, defaultValue: Bool = false) -> Binding<Bool> {
        Binding(get: { current[key]?.flag ?? defaultValue }, set: { update(key, .bool($0)) })
    }

    private func number(_ key: String, defaultValue: Double) -> Binding<Double> {
        Binding(get: { current[key]?.number ?? defaultValue }, set: { update(key, .number($0)) })
    }

    private func field(_ label: String, _ key: String, _ fallback: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, value: number(key, defaultValue: fallback), format: .number)
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(curve["source"]?.text ?? "") · Raw (grey) and processed (cyan) · Markers show events")
                .font(.caption2).foregroundStyle(.secondary)
            Canvas { context, size in
                let duration = curve["duration"]?.number ?? 1
                for event in curve["events"]?.array ?? [] {
                    let x = (event.fields?["time"]?.number ?? 0) / duration * size.width
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                                   with: .color(.orange.opacity(0.26)))
                }
                for (key, color) in [("raw", Color.gray), ("processed", .cyan)] {
                    let values = curve[key]?.array?.compactMap(\.number) ?? []
                    guard values.count > 1, let low = values.min(), let high = values.max() else { continue }
                    let trace = Path { path in
                        for (i, v) in values.enumerated() {
                            let point = CGPoint(x: Double(i) / Double(values.count - 1) * size.width,
                                                y: (1 - (v - low) / max(0.00001, high - low)) * (size.height - 4))
                            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                    }
                    context.stroke(trace, with: .color(color), lineWidth: 1.3)
                }
                let x = min(1, position * 1_000_000 / duration) * size.width
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(.white.opacity(0.75)))
            }
            .accessibilityLabel("Audio, modulation and musical event timeline")
        }
    }

    @MainActor private func inspect() async {
        do { curve = try await studio.automation("automation-curve", fields: ["route": .object(current)]); status = "" }
        catch { status = error.localizedDescription }
    }

    @MainActor private func reset() async {
        do {
            let response = try await studio.automation("automation-defaults")
            routes = response["routes"]?.array?.compactMap(\.fields) ?? []
            selection = 0
            usingDefaults = true
            await apply(save: false)
        } catch { status = error.localizedDescription }
    }

    @MainActor private func apply(save: Bool, name: String? = nil) async {
        busy = true
        defer { busy = false }
        do {
            let action = name != nil ? "automation-preset" : save ? "automation-save" : "automation"
            warnings = try await studio.applyAutomation(action, routes: usingDefaults ? nil : routes,
                                                        reset: usingDefaults, name: name)
            if let name {
                status = "Saved preset \(name)."
                presetName = ""
                await studio.loadStats()
            } else {
                status = save ? "Saved with the song." : "Routes applied."
            }
        } catch { status = error.localizedDescription }
    }
}
