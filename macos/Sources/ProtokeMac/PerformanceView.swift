import ProtokeCore
import SwiftUI

/// The director's effects, one row each: a switch, and what can be set about it once it is opened.
struct DirectorEffectRows: View {
    @Bindable var studio: StudioModel
    @State private var open: Set<String> = []

    private var isArtwork: Bool { WorkspaceRules.showsArtworkPerformance(studio.settings, hasArtwork: studio.hasArtwork) }
    private var stems: [(id: String, role: String)] { (studio.track?.summary.acousticSources ?? []).map { ($0.id, $0.role) } }

    var body: some View {
        ForEach(WorkspaceRules.directorEffects(studio.settings, hasArtwork: studio.hasArtwork)) { effect in
            let isOn = WorkspaceRules.isOn(effect.id, studio.settings)
            DisclosureGroup(isExpanded: Binding(get: { isOn && open.contains(effect.id) }, set: { if $0 { open.insert(effect.id) } else { open.remove(effect.id) } })) {
                AmountSlider(label: effect.strength, value: Binding(get: { WorkspaceRules.amount(of: effect.id, studio.settings) },
                                                                    set: { WorkspaceRules.setAmount($0, of: effect.id, in: &studio.settings) }), range: 0...2, percent: true)
                if effect.id == "bars" { bars }
                if effect.id == "subjects" {
                    Picker("Together or apart", selection: studio.text("directorSubjects", fallback: "independent")) {
                        Text("Each to their own voice").tag("independent")
                        Text("Together").tag("collective")
                    }
                    .help("Found automatically. A picture without clear subjects only lights up.")
                }
            } label: {
                Toggle(effect.title, isOn: Binding(get: { isOn }, set: { on in
                    WorkspaceRules.turn(effect.id, on: on, in: &studio.settings)
                    if on { open.insert(effect.id) } else { open.remove(effect.id) }
                }))
                .help(effect.about)
            }
        }
        if !isArtwork || studio.settings["compositionMode"]?.text == "hybrid" {
            Picker("Head movement", selection: studio.text("directorDance", fallback: "automatic")) {
                Text("Automatic").tag("automatic")
                Text("Figure eight").tag("infinity")
                Text("Sway").tag("sway")
                Text("Nod").tag("nod")
                Text("Still").tag("still")
            }
            .help("On the song's beat. It rests where the beat is unsure. Mouth and eyes stay as they are.")
        }
    }

    @ViewBuilder private var bars: some View {
        AmountSlider(label: "Height", value: studio.number("directorBarHeight", fallback: 0.48), range: 0.05...1.5, percent: true)
            .help("How tall the loudest bar wants to be, of the picture's height")
        AmountSlider(label: "Baseline", value: studio.number("directorBarBaseline", fallback: 0.661), range: 0.05...0.98, percent: true)
            .help("Where the bars stand, from the top of the picture")
        AmountSlider(label: "Maximum reach", value: studio.number("directorBarReach", fallback: 0.351), range: 0.05...1.5, percent: true)
            .help("No bar goes further than this. Large values let them leave the picture.")
        bank("Left side", "directorBankLeft")
        bank("Right side", "directorBankRight")
        HStack {
            Spacer()
            Button("Reset") { studio.settings.merge(WorkspaceRules.barStandard) { _, standard in standard } }.controlSize(.small).accessibilityLabel("Reset the bars")
        }
    }

    private func bank(_ label: String, _ key: String) -> some View {
        let choices = WorkspaceRules.bankChoices(stems), chosen = studio.settings[key]?.text ?? "master"
        return Picker(label, selection: studio.text(key, fallback: "master")) {
            ForEach(choices, id: \.id) { Text($0.title).tag($0.id) }
            if !choices.contains(where: { $0.id == chosen }) { Text("Whole song (no such stem)").tag(chosen) }
        }
        .help("What these bars listen to")
    }
}
