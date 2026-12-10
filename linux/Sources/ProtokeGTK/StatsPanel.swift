import CGtk
import Foundation
import ProtokeCore

final class StatsPanel {
    private let studio: LinuxStudio
    private let api: StudioAPI
    private let window: Widget
    private let body = vertical()
    private let subtitle = textLabel("")
    private let issue = textLabel("", wrap: true)
    private var stats: Statistics?
    private var working = false

    init(studio: LinuxStudio, api: StudioAPI) {
        self.studio = studio
        self.api = api
        window = panelWindow(studio.window, title: "Render stats", width: 720, height: 640)
    }

    func present() {
        let layout = vertical()
        margin(layout, 16)
        gtk_widget_add_css_class(issue, "error")
        gtk_widget_set_visible(issue, 0)
        let actions = horizontal()
        let window = self.window
        append(actions, button("Refresh") { [weak self] in self?.load() },
               button("Done", primary: true) { gtk_window_close(gtkTyped(window)) })
        gtk_widget_set_halign(actions, GTK_ALIGN_END)
        append(layout, heading("Render stats"), subtitle, scrollPanel(body), issue, actions)
        gtk_window_set_child(gtkTyped(window), layout)
        presentPanel(window, ownedBy: self)
        load()
    }

    private func load(saving save: (name: String, look: String)? = nil) {
        guard !working else { return }
        working = true
        setIssue(nil)
        redraw()
        Task.detached { [weak self, api] in
            let result: Result<Statistics, Error>
            do {
                if let save {
                    result = .success(try await api.request("api/stats/preset",
                                                          ["name": .string(save.name), "look": .string(save.look)]))
                } else {
                    result = .success(try await api.request("api/stats"))
                }
            } catch { result = .failure(error) }
            onGTK { [weak self] in
                guard let self else { return }
                working = false
                switch result {
                case .success(let stats): self.stats = stats
                case .failure(let error): setIssue(error.localizedDescription)
                }
                redraw()
            }
        }
    }

    private func setIssue(_ message: String?) {
        gtk_label_set_text(gtkOpaque(issue), message ?? "")
        gtk_widget_set_visible(issue, message == nil ? 0 : 1)
    }

    private func redraw() {
        clearBox(body)
        guard let stats else {
            gtk_label_set_text(gtkOpaque(subtitle), working ? "Loading render history…" : "Render history unavailable")
            return
        }
        let title = stats.total == 1 ? "1 completed export" : "\(stats.total) completed exports"
        gtk_label_set_text(gtkOpaque(subtitle), working ? "Updating render history…" : title)
        if stats.total == 0 {
            append(body, textLabel("Complete a video export to see usage and save its settings as a preset.", wrap: true))
        }
        if !stats.choices.isEmpty || !stats.effects.isEmpty {
            let effects = horizontal()
            gtk_box_set_homogeneous(gtkTyped(effects), 1)
            append(effects, effectGroup("Selected effects", stats.choices), effectGroup("Effects in exports", stats.effects))
            append(body, effects)
        }
        if !stats.popular.isEmpty {
            let looks = vertical()
            append(looks, heading("Popular looks", style: "heading"))
            for look in stats.popular {
                append(looks, lookRow(describe(look.settings), settings: look.settings, count: look.count, id: look.id))
            }
            append(body, looks)
        }
        if !stats.presets.isEmpty {
            let presets = vertical()
            append(presets, heading("Saved presets", style: "heading"))
            for preset in stats.presets {
                append(presets, lookRow(preset.name, settings: preset.settings))
            }
            append(body, presets)
        }
    }

    private func effectGroup(_ title: String, _ effects: [Statistics.Effect]) -> Widget {
        let group = vertical(5)
        append(group, heading(title, style: "heading"))
        if effects.isEmpty { append(group, textLabel("No effects recorded")) }
        for effect in effects {
            let row = horizontal()
            let label = textLabel(effectName(effect.key))
            gtk_widget_set_hexpand(label, 1)
            append(row, label, textLabel(String(effect.count)))
            append(group, row)
        }
        return settingsCard(group)
    }

    private func lookRow(_ title: String, settings: StudioSettings, count: Int? = nil, id: String? = nil) -> Widget {
        let header = horizontal()
        let name = heading(title, style: "heading")
        gtk_widget_set_hexpand(name, 1)
        append(header, name)
        if let count { append(header, textLabel(count == 1 ? "1 export" : "\(count) exports")) }
        append(header, button("Apply", enabled: studio.editable && !studio.locked && !working) { [weak self] in
            guard let self, studio.editable, !studio.locked else { return }
            studio.applyLook(settings)
            gtk_window_close(gtkTyped(window))
        })
        if let id {
            append(header, button("Save Preset…", enabled: !working) { [weak self] in
                guard let self else { return }
                askPresetName(window, title: "Save Render Preset") { [weak self] name in
                    self?.load(saving: (name, id))
                }
            })
        }
        let details = gtk_expander_new("Settings")!
        let ordered = settings.keys.sorted()
        let rows = vertical(4)
        margin(rows, 6)
        for key in ordered {
            if let value = settings[key], value != .null {
                append(rows, textLabel("\(settingName(key))  \(settingValue(value))", wrap: true))
            }
        }
        gtk_expander_set_child(gtkOpaque(details), rows)
        let description = id == nil ? describe(settings) : summary(settings)
        return settingsCard(header, textLabel(description, wrap: true), details)
    }

    private func describe(_ settings: StudioSettings) -> String {
        var labels = ["lyricPalette", "format"].compactMap { settings[$0]?.text?.capitalized }
        let controls = settings["motionControls"]?.fields
        if controls?["frame"]?.flag == true || (controls == nil && settings["visualMode"]?.text == "party") {
            labels.append(effectName(settings["partyEffect"]?.text ?? "shuffle"))
        } else if controls == nil, let mode = settings["visualMode"]?.text {
            labels.append(mode.capitalized)
        }
        return labels.isEmpty ? "Render look" : labels.joined(separator: " · ")
    }

    private func summary(_ settings: StudioSettings) -> String {
        let controls = settings["motionControls"]?.fields
        var labels = [settings["font"]?.text]
        if controls?["frame"]?.flag == true, let strength = controls?["frameStrength"]?.number {
            let speed = controls?["frameSpeed"]?.number ?? 1
            labels.append("\(Int((strength * 100).rounded()))% at \(settingValue(.number(speed)))× motion")
        }
        if controls?["lights"]?.flag == true { labels.append("Edge lighting") }
        if controls?["hue"]?.flag == true { labels.append("Hue shifts") }
        if settings["extremeMode"]?.flag == true { labels.append("Extreme Strobe") }
        return labels.compactMap { $0 }.joined(separator: " · ")
    }

    private func effectName(_ key: String) -> String {
        studio.defaults["motionOptions"]?.fields?[key]?.text ?? key.replacingOccurrences(of: "-", with: " ").capitalized
    }
}

private func settingName(_ key: String) -> String {
    key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
}

private func settingValue(_ value: JSONValue) -> String {
    switch value {
    case .null: "Default"
    case .bool(let flag): flag ? "On" : "Off"
    case .number(let number): number.formatted(.number.precision(.fractionLength(0...2)))
    case .string(let text): text.isEmpty ? "Default" : text
    case .array(let array): array.map(settingValue).joined(separator: ", ")
    case .object(let values): values.keys.sorted().compactMap { key in
        values[key].map { "\(settingName(key)) \(settingValue($0))" }
    }.joined(separator: " · ")
    }
}
