import CGtk
import Foundation
import ProtokeCore

extension LinuxStudio {
    func changeMusicPreset() {
        guard let api, let jobID, let presets = defaults["automationPresets"]?.array?.compactMap(\.text),
              !presets.isEmpty else { return }
        let command = trackCommandForMusic(jobID)
        withoutPlaybackReset({
            try await api.request("api/studio/automation-state", command, as: StudioSettings.self)
        }) { [weak self] result in
            guard let self else { return }
            var choice = result["automationPreset"]?.text ?? "off"
            let selector = menu(presets.map { ($0, $0.capitalized) }, selected: choice) { choice = $0 }
            showDialog(window, title: "Music Preset", content: field("Preset", selector), actions: ["Apply"], defaultResponse: 0) { [weak self] _ in
                let request = command.merging(["preset": JSONValue.string(choice)]) { _, new in new }
                self?.withoutPlaybackReset({
                    try await api.request("api/studio/automation-switch", request, as: StudioSettings.self)
                }) { [weak self] _ in
                    guard let self, liveRenderer != nil else { return }
                    closeLivePreview()
                    timeline?.updateLiveControls()
                    toggleLivePreview()
                }
            }
        }
    }

    private func trackCommandForMusic(_ jobID: String) -> StudioSettings {
        ["jobId": .string(jobID), "track": .number(Double(trackIndex))]
    }

    func editModulation() {
        guard let api, let jobID, track?.summary.acousticSources?.isEmpty == false else { return }
        let command = trackCommandForMusic(jobID)
        withoutPlaybackReset({
            let settings: StudioSettings = try await api.request("api/studio/automation-state", command)
            let routes: [StudioSettings]
            if let custom = settings["automationRoutes"]?.array {
                routes = custom.compactMap(\.fields)
            } else {
                let builtIn: StudioSettings = try await api.request("api/studio/automation-defaults", command)
                routes = builtIn["routes"]?.array?.compactMap(\.fields) ?? []
            }
            return (routes, settings["automationIntensity"]?.number ?? 1)
        }) { [weak self] routes, intensity in
            guard let self else { return }
            if routes.isEmpty { self.showError("This look has no modulation routes."); return }
            self.routeDialog(routes, intensity: intensity, command: command, api: api)
        }
    }

    private func routeDialog(_ initial: [StudioSettings], intensity: Double,
                             command: StudioSettings, api: StudioAPI) {
        let form = vertical(9)
        let strength = gtk_spin_button_new_with_range(-8, 8, 0.005)!
        let overall = gtk_spin_button_new_with_range(0, 1.5, 0.05)!
        let enabled = toggle("Enabled", true) { _ in }
        gtk_spin_button_set_digits(gtkOpaque(strength), 3)
        gtk_spin_button_set_digits(gtkOpaque(overall), 2)
        gtk_spin_button_set_value(gtkOpaque(overall), intensity)
        var routes = initial
        var index = 0
        func store() {
            routes[index]["amount"] = .number(gtk_spin_button_get_value(gtkOpaque(strength)))
            routes[index]["enabled"] = .bool(gtk_check_button_get_active(gtkTyped(enabled)) != 0)
        }
        func load() {
            gtk_spin_button_set_value(gtkOpaque(strength), routes[index]["amount"]?.number ?? 1)
            gtk_check_button_set_active(gtkTyped(enabled), routes[index]["enabled"]?.flag == false ? 0 : 1)
        }
        let names = routes.enumerated().map { index, route in
            (String(index), "\(route["source"]?.text ?? "") · \(route["feature"]?.text ?? "") → \(route["parameter"]?.text ?? "")")
        }
        let selector = menu(names, selected: "0") { selection in
            guard let updated = Int(selection), routes.indices.contains(updated) else { return }
            store()
            index = updated
            load()
        }
        load()
        append(form, field("Route", selector), field("Strength", strength), enabled, field("Overall intensity", overall))
        showDialog(window, title: "Edit Modulation", content: form, actions: ["Apply", "Save with Song"], defaultResponse: 0) { [weak self] action in
            guard let self else { return }
            store()
            var payload = command
            payload["automationRoutes"] = .array(routes.map(JSONValue.object))
            payload["automationIntensity"] = .number(gtk_spin_button_get_value(gtkOpaque(overall)))
            let endpoint = action == 1 ? "automation-save" : "automation"
            let request = payload
            self.withoutPlaybackReset({ try await api.request("api/studio/\(endpoint)", request, as: StudioSettings.self) }) { [weak self] result in
                guard let self else { return }
                if let missing = result["patch"]?.fields?["unavailable"]?.array?.compactMap(\.text), !missing.isEmpty {
                    showError("Unavailable routes: \(missing.joined(separator: ", "))")
                }
                guard liveRenderer != nil else { return }
                livePatch = result["patch"]?.fields.map(JSONValue.object)
                liveIntensity = request["automationIntensity"]?.number ?? 1
                timeline?.updateLiveControls()
                requestLiveFrame(supersede: true)
            }
        }
    }
}
