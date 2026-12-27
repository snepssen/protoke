import ProtokeCore
import SwiftUI

/// The controls of Fixed Focus: where the active text stands and what is shown beside it.
struct FocusControls: View {
    @Bindable var studio: StudioModel
    @State private var details = false

    var body: some View {
        AmountSlider(label: "Size", value: studio.number("focusSize", fallback: 0.12), range: 0.04...0.4, percent: true)
            .help("One size for the whole song.")
        AmountSlider(label: "Box width", value: studio.number("focusWidth", fallback: 0.44), range: 0.1...0.95, percent: true)
            .help("The space kept for the active text. Upcoming text starts after it, whatever the word.")
        Text("The longest word has to fit its box. A wider box allows larger text.").font(.caption).foregroundStyle(.secondary)
        Picker("Alignment", selection: studio.text("focusAlign", fallback: "center")) {
            Text("Left").tag("left")
            Text("Centre").tag("center")
            Text("Right").tag("right")
        }
        AmountSlider(label: "Horizontal", value: studio.number("focusX", fallback: 0.3), range: 0.05...0.95, percent: true)
        AmountSlider(label: "Vertical", value: studio.number("focusY", fallback: 0.74), range: 0.05...0.95, percent: true)
        HStack {
            Text("You can also drag the text in the preview.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Reset") { studio.settings.merge(FocusPlacement.standard) { _, standard in standard } }.controlSize(.small)
                .accessibilityLabel("Reset lyric position")
        }
        AmountSlider(label: "Linger", value: studio.number("focusLinger", fallback: 0), range: 0...2, suffix: " s")
            .help("How long text stays after its sound ends. The next text always starts on time.")
        Picker("Upcoming text", selection: studio.text("focusAhead", fallback: "words")) {
            Text("None").tag("none")
            Text("Segments").tag("segments")
            Text("Words").tag("words")
        }
        if FocusPlacement.showsUpcoming(studio.settings) {
            Picker("How many", selection: studio.integer("focusCount", fallback: 3)) {
                ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
            }
            Picker("Position", selection: studio.text("focusNextPlace", fallback: "right")) {
                Text("Right of the active text").tag("right")
                Text("Below the active text").tag("below")
            }
            Picker("Arrangement", selection: studio.text("focusFlow", fallback: "horizontal")) {
                Text("Row").tag("horizontal")
                Text("Stack").tag("vertical")
            }
            DisclosureGroup("Upcoming text style", isExpanded: $details) {
                AmountSlider(label: "Size", value: studio.number("focusNextSize", fallback: 0.42), range: 0.2...0.9, percent: true)
                AmountSlider(label: "Opacity", value: studio.number("focusOpacity", fallback: 0.7), range: 0.1...1, percent: true)
                AmountSlider(label: "Spacing", value: studio.number("focusSpacing", fallback: 0.3), range: 0...1.5, percent: true)
                AmountSlider(label: "Across", value: studio.number("focusNextX", fallback: 0), range: -0.9...0.9, percent: true)
                AmountSlider(label: "Down", value: studio.number("focusNextY", fallback: 0), range: -0.9...0.9, percent: true)
            }
        }
    }
}

/// Outlines over the preview that move the active and the upcoming text. They show under the pointer, in the Studio workspace only.
struct FocusHandles: View {
    @Bindable var studio: StudioModel
    @State private var inside = false
    @State private var held: (handle: FocusPlacement.Handle, settings: StudioSettings)?

    var body: some View {
        if FocusPlacement.isOn(studio.settings), studio.step == .look, !studio.focusPreview, studio.job?.running != true {
            GeometryReader { area in
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                    if inside || held != nil {
                        if let held, held.handle == .active { guides(area.size) }
                        outline(.active, area.size)
                        if FocusPlacement.showsUpcoming(studio.settings) { outline(.next, area.size) }
                    }
                }
                .onHover { inside = $0 }
                .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                    let start = held ?? (FocusPlacement.handle(at: drag.startLocation.x / area.size.width, drag.startLocation.y / area.size.height, studio.settings), studio.settings)
                    held = start
                    studio.settings.merge(FocusPlacement.moved(start.handle, from: start.settings, by: drag.translation.width / area.size.width,
                                                               drag.translation.height / area.size.height)) { _, moved in moved }
                }.onEnded { _ in held = nil })
            }
            .accessibilityHidden(true)
        }
    }

    private func outline(_ handle: FocusPlacement.Handle, _ size: CGSize) -> some View {
        let box = FocusPlacement.box(handle, studio.settings), on = held?.handle == handle
        return RoundedRectangle(cornerRadius: 4)
            .strokeBorder(.white.opacity(on ? 1 : 0.75), style: StrokeStyle(lineWidth: on ? 2 : 1, dash: handle == .active ? [] : [4, 3]))
            .shadow(color: .black, radius: 1)
            .frame(width: box.width * size.width, height: box.height * size.height)
            .offset(x: box.x * size.width, y: box.y * size.height)
    }

    /// Lines through the middle, once the text is on them.
    @ViewBuilder private func guides(_ size: CGSize) -> some View {
        let spot = FocusPlacement.spot(.active, studio.settings)
        if spot.x == 0.5 { Rectangle().fill(.white.opacity(0.5)).frame(width: 1, height: size.height).offset(x: size.width / 2) }
        if spot.y == 0.5 { Rectangle().fill(.white.opacity(0.5)).frame(width: size.width, height: 1).offset(y: size.height / 2) }
    }
}
