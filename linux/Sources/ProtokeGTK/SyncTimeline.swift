import CGtk
import Foundation
import ProtokeCore

final class SyncTimeline {
    let view = vertical(9)
    private let canvas = gtk_drawing_area_new()!
    private var entries: (start: Widget, end: Widget)?
    private unowned let studio: LinuxStudio
    private let track: Track
    private var drag: Drag?
    private let ruler = 22.0
    private let wordLane = 111.0

    private enum Target {
        case start, end, word, select(Int), playhead
    }

    private struct Drag {
        let target: Target
        let x: Double
        let start: Double
        let window: ClosedRange<Double>
        let width: Double

        func seconds(at offset: Double) -> Double {
            window.lowerBound + (x + offset) * (window.upperBound - window.lowerBound) / width
        }
    }

    init(studio: LinuxStudio, track: Track) {
        self.studio = studio
        self.track = track
        build()
    }

    private func build() {
        gtk_drawing_area_set_content_height(gtkTyped(canvas), 146)
        gtk_widget_set_tooltip_text(canvas, "Drag the selected word or its edges. Click a word to select it.")
        let ref = Unmanaged.passUnretained(self).toOpaque()
        gtk_drawing_area_set_draw_func(gtkTyped(canvas), { _, context, width, _, data in
            if let context, let data, width > 0 {
                Unmanaged<SyncTimeline>.fromOpaque(data).takeUnretainedValue().draw(context, width: Double(width))
            }
        }, ref, nil)
        let gesture = gtk_gesture_drag_new()!
        gtk_gesture_single_set_button(gesture, 1)
        onDrag(gesture, "drag-begin") { [weak self] x, y in self?.beginDrag(x: x, y: y) }
        onDrag(gesture, "drag-update") { [weak self] x, _ in self?.moveDrag(x) }
        onDrag(gesture, "drag-end") { [weak self] x, _ in self?.endDrag(x) }
        gtk_widget_add_controller(canvas, gesture)
        append(view, canvas)
        let zoomRow = horizontal()
        let maximumSpan = max(0.001, studio.duration)
        let zoom = gtk_spin_button_new_with_range(min(1, maximumSpan), maximumSpan, 0.5)!
        gtk_spin_button_set_digits(gtkOpaque(zoom), 2)
        gtk_spin_button_set_update_policy(gtkOpaque(zoom), GTK_UPDATE_IF_VALID)
        gtk_spin_button_set_value(gtkOpaque(zoom), min(studio.timelineSpan, maximumSpan))
        gtk_editable_set_width_chars(gtkOpaque(zoom), 6)
        onSignal(zoom, "value-changed") { [weak self] in
            guard let self else { return }
            studio.timelineSpan = gtk_spin_button_get_value(gtkOpaque(zoom))
            gtk_widget_queue_draw(canvas)
        }
        append(zoomRow, textLabel("Visible span"), zoom, textLabel("s"), button("Show Playhead") { [weak self] in
            guard let self else { return }
            studio.timelineCentre = studio.cursor
            gtk_widget_queue_draw(canvas)
        })
        append(view, zoomRow)
        if let timing = studio.timing {
            let start = entry(""), end = entry("")
            entries = (start, end)
            updateEntries()
            for item in [start, end] {
                gtk_widget_set_sensitive(item, timing.canSave ? 1 : 0)
                onSignal(item, "activate") { [weak self] in
                    guard let self, readEntries() else { return }
                    studio.timelineCentre = (item == start ? studio.timing?.start : studio.timing?.end) ?? studio.cursor
                    gtk_widget_queue_draw(canvas)
                }
            }
            let limits = horizontal()
            append(limits, textLabel("Available range   \(timingText(timing.low)) – \(timingText(timing.high))"))
            if let left = track.focus?.leftAnchor {
                append(limits, button("Edit Previous Match") { [weak self] in self?.studio.selectWord(left) })
            }
            if let right = track.focus?.rightAnchor {
                append(limits, button("Edit Next Match") { [weak self] in self?.studio.selectWord(right) })
            }
            let times = horizontal(14)
            append(times, field("Word start", start), field("Word end", end),
                   button("Set Start at Playhead", enabled: timing.canSave) { [weak self] in self?.setEdge(start: true) },
                   button("Set End at Playhead", enabled: timing.canSave) { [weak self] in self?.setEdge(start: false) })
            append(view, times, limits)
        } else if track.canEditWords == true {
            append(view, note("Word review is complete. Select a word to adjust it."))
        }
    }

    func redraw() { gtk_widget_queue_draw(canvas) }

    private func setEdge(start: Bool) {
        guard readEntries() else { return }
        if start { studio.timing?.moveStart(to: studio.cursor) } else { studio.timing?.moveEnd(to: studio.cursor) }
        updateEntries()
        studio.schedulePreview(force: true)
    }

    func readEntries() -> Bool {
        guard let timing = studio.timing, timing.canSave, let entries else { return true }
        let a = value(entries.start), b = value(entries.end)
        if a == timingText(timing.start), b == timingText(timing.end) { return true }
        guard let low = parseStudioTime(a), let high = parseStudioTime(b),
              low >= timing.low - 0.00051, high <= timing.high + 0.00051,
              high - low + 0.00001 >= TimingDraft.minimum else {
            studio.showError("Enter start and end inside the word’s available range, at least 60 ms apart.")
            return false
        }
        studio.timing = TimingDraft(low: timing.low, high: timing.high, start: low, end: high)
        studio.showError(nil)
        updateEntries()
        return true
    }

    private func updateEntries() {
        guard let timing = studio.timing, let entries else { return }
        gtk_editable_set_text(gtkOpaque(entries.start), timingText(timing.start))
        gtk_editable_set_text(gtkOpaque(entries.end), timingText(timing.end))
        gtk_widget_queue_draw(canvas)
    }

    private func timingText(_ seconds: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds)
    }

    private func beginDrag(x: Double, y: Double) {
        drag = nil
        guard readEntries() else { return }
        let width = Double(gtk_widget_get_width(canvas))
        guard width > 0 else { return }
        studio.playback?.pause()
        studio.stageView.update()
        let window = studio.timelineWindow
        drag = Drag(target: hit(x: x, y: y, window: window, width: width), x: x,
                    start: studio.timing?.start ?? 0, window: window, width: width)
    }

    private func moveDrag(_ offset: Double) {
        guard let drag else { return }
        let time = drag.seconds(at: offset)
        switch drag.target {
        case .start:
            studio.timing?.moveStart(to: time)
        case .end:
            studio.timing?.moveEnd(to: time)
        case .word:
            studio.timing?.moveWord(to: drag.start + time - drag.seconds(at: 0))
        case .playhead:
            studio.scrub(time)
            return
        case .select:
            return
        }
        updateEntries()
    }

    private func endDrag(_ offset: Double) {
        guard let drag else { return }
        if abs(offset) >= 1 { moveDrag(offset) }
        self.drag = nil
        switch drag.target {
        case .select(let index) where abs(offset) < 6:
            // Selection can rebuild the view. Let GTK finish emitting drag-end first.
            onGTK { [weak self] in self?.studio.selectWord(index) }
        case .playhead:
            studio.scrub(drag.seconds(at: offset))
            onGTK { [weak self] in self?.studio.commitTiming() }
        default:
            // The preview shows the word at the time being tried.
            studio.schedulePreview(force: true)
        }
    }

    private func hit(x: Double, y: Double, window: ClosedRange<Double>, width: Double) -> Target {
        guard y >= ruler else { return .playhead }
        func pixel(_ time: Double) -> Double { coordinate(time, in: window, width: width) }
        if let draft = studio.timing, draft.canSave {
            let a = pixel(draft.start), b = pixel(draft.end)
            if y < wordLane || b - a >= 24 {
                if abs(x - a) <= 6, abs(x - a) <= abs(x - b) { return .start }
                if abs(x - b) <= 6 { return .end }
            }
            if y >= wordLane, (a...max(a + 14, b)).contains(x) { return .word }
        }
        if y >= wordLane, track.canEditWords == true, let index = track.words.indices.first(where: { index in
            let word = track.words[index]
            return index != track.focus?.index && word.end >= window.lowerBound && word.start <= window.upperBound
                && (pixel(word.start)...max(pixel(word.start) + 2, pixel(word.end))).contains(x)
        }) { return .select(index) }
        return .playhead
    }

    private func coordinate(_ time: Double, in window: ClosedRange<Double>, width: Double) -> Double {
        (time - window.lowerBound) * width / (window.upperBound - window.lowerBound)
    }

    private func draw(_ cr: OpaquePointer, width: Double) {
        let window = studio.timelineWindow
        let span = window.upperBound - window.lowerBound
        func x(_ time: Double) -> Double { coordinate(time, in: window, width: width) }
        cairo_set_source_rgb(cr, 0.09, 0.10, 0.13)
        cairo_paint(cr)
        if let draft = studio.timing {
            cairo_set_source_rgb(cr, 0.29, 0.21, 0.12)
            cairo_rectangle(cr, x(draft.start), ruler, x(draft.end) - x(draft.start), wordLane - ruler)
            cairo_fill(cr)
        }
        cairo_set_source_rgb(cr, 0.69, 0.72, 0.77)
        let ideal = span * 75 / width
        let base = pow(10, floor(log10(ideal)))
        let step = ([1.0, 2, 5, 10].first { $0 * base >= ideal } ?? 10) * base
        for time in stride(from: ceil(window.lowerBound / step) * step, through: window.upperBound, by: step) {
            cairo_rectangle(cr, x(time), ruler - 5, 1, 5)
            cairo_fill(cr)
            drawText(cr, String(format: "%.2f", time), x: x(time) + 3, y: 1)
        }
        if let visual = track.visuals {
            drawWave(cr, visual: visual, window: window, width: width)
        }
        for index in track.words.indices where index != track.focus?.index {
            let word = track.words[index]
            guard word.end >= window.lowerBound, word.start <= window.upperBound else { continue }
            drawBox(cr, word.text, left: x(word.start), right: x(word.end), width: width, selected: false)
        }
        if let draft = studio.timing, let focus = track.focus {
            cairo_set_source_rgb(cr, 1, 0.72, 0.30)
            for edge in [x(draft.start), x(draft.end)] {
                cairo_rectangle(cr, edge, ruler, 1, wordLane - ruler)
                cairo_fill(cr)
                cairo_arc(cr, edge, wordLane - 5, 3.5, 0, 2 * .pi)
                cairo_fill(cr)
            }
            drawBox(cr, focus.text, left: x(draft.start), right: max(x(draft.start) + 14, x(draft.end)),
                    width: width, selected: true)
        }
        cairo_set_source_rgba(cr, 1, 1, 1, 0.88)
        cairo_rectangle(cr, x(studio.cursor), 0, 1, 146)
        cairo_fill(cr)
    }

    private func drawWave(_ cr: OpaquePointer, visual: VisualAnalysis, window: ClosedRange<Double>, width: Double) {
        let wave = visual.vocalWave ?? visual.wave
        guard !wave.isEmpty else { return }
        let span = window.upperBound - window.lowerBound
        let columns = max(1, Int(width / 3))
        let step = span * visual.waveRate / Double(columns)
        let first = window.lowerBound * visual.waveRate
        cairo_set_source_rgba(cr, 0.74, 0.77, 0.81, 0.78)
        for column in 0..<columns {
            let low = min(wave.count - 1, Int(first + Double(column) * step))
            let high = min(wave.count - 1, Int(first + Double(column + 1) * step))
            let amplitude = max(1, min(1, (wave[low...high].max() ?? 0) / 100) * (wordLane - ruler - 10))
            cairo_rectangle(cr, Double(column) * 3, (wordLane + ruler - amplitude) / 2, 2, amplitude)
        }
        cairo_fill(cr)
    }

    private func drawBox(_ cr: OpaquePointer, _ text: String, left: Double, right: Double, width: Double, selected: Bool) {
        let a = max(0, left), b = min(width, max(left + 2, right))
        guard b > a else { return }
        cairo_save(cr)
        cairo_rectangle(cr, a, wordLane + 1, b - a - min(1, (b - a) / 2), 28)
        cairo_clip(cr)
        if selected { cairo_set_source_rgb(cr, 1, 0.72, 0.30) }
        else { cairo_set_source_rgb(cr, 0.25, 0.27, 0.32) }
        cairo_paint(cr)
        if selected { cairo_set_source_rgb(cr, 0.09, 0.10, 0.13) }
        else { cairo_set_source_rgb(cr, 0.92, 0.93, 0.95) }
        drawText(cr, text, x: a + 5, y: wordLane + 6)
        cairo_restore(cr)
    }

    private func drawText(_ cr: OpaquePointer, _ text: String, x: Double, y: Double) {
        if let layout = gtk_widget_create_pango_layout(canvas, text) {
            cairo_move_to(cr, x, y)
            pango_cairo_show_layout(cr, layout)
            g_object_unref(UnsafeMutableRawPointer(layout))
        }
    }
}
