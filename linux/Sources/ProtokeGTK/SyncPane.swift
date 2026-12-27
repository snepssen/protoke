import CGtk
import Foundation
import ProtokeCore

/// Sync: the performed lyric timeline below the preview, and what analysis found at the side.
extension LinuxStudio {
    func syncEditor() -> Widget {
        let editor = vertical(8)
        guard let track else {
            append(editor, note("Prepare the queue in Media to review the performed lyric timeline."))
            return editor
        }
        let actions = horizontal(6)
        if track.focus != nil {
            append(actions, hint(button("Audition Word") { [weak self] in self?.togglePlayback(word: true) }, "Play the selected word with a little context (Alt+L)"))
        }
        if track.vocalPreview {
            append(actions, toggle("Isolated vocal", vocals) { [weak self] on in
                self?.vocals = on
                self?.replaceAudio()
            })
        }
        let words = textLabel(track.focus.map { "\($0.previous)  \($0.text)  \($0.next)" } ?? "")
        if let focus = track.focus {
            let text = [focus.previous, focus.text, focus.next].map { word in
                word.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            }
            gtk_label_set_markup(gtkOpaque(words), "\(text[0])  <b>\(text[1])</b>  \(text[2])")
        }
        gtk_label_set_ellipsize(gtkOpaque(words), PANGO_ELLIPSIZE_END)
        gtk_label_set_xalign(gtkOpaque(words), 0.5)
        gtk_widget_set_hexpand(words, 1)
        append(actions, words)
        if let focus = track.focus {
            append(actions, button("Previous", enabled: focus.index > 0) { [weak self] in self?.selectWord(focus.index - 1) })
            if let next = track.pendingWord, next != focus.index {
                append(actions, button("Next Unreviewed") { [weak self] in self?.selectWord(next) })
            }
            append(actions, button("Leave Untimed") { [weak self] in self?.saveWord(untimed: true) },
                   button(focus.index == track.pendingWord ? "Save & Next" : "Save Timing", primary: true, enabled: timing?.canSave == true) { [weak self] in
                       self?.saveWord(untimed: false)
                   })
        } else if let next = nextPending(after: trackIndex), next != trackIndex {
            append(actions, button("Next Song", primary: true) { [weak self] in self?.openTrack(next) })
        }
        let timeline = SyncTimeline(studio: self, track: track)
        self.timeline = timeline
        append(editor, actions, timeline.view)
        return editor
    }

    func syncInspector() -> Widget {
        let pane = vertical(6)
        guard let track else {
            append(pane, note(running ? "Preparation is running." : "Timing appears after preparation."))
            return pane
        }
        var song: [Widget] = []
        if let job, job.review.count > 1 {
            let ready = job.review.enumerated().compactMap { index, item in
                item.flatMap { $0.error == nil && $0.output != nil ? (key: String(index), title: "\($0.name) · \($0.remaining ?? 0) pending") : nil }
            }
            song.append(menu(ready, selected: String(trackIndex)) { [weak self] key in
                if let index = Int(key) { onGTK { self?.openTrack(index) } }
            })
        }
        if let summary = track.summary.performance {
            song.append(textLabel(summary.analysis, wrap: true))
            song.append(note("\(summary.unresolved) uncertain or absent · \(summary.added ?? 0) added · \(summary.repeated ?? 0) repeated · \(summary.fragments ?? 0) vocal fragments"))
            if let lyrics = summary.lyrics {
                if lyrics.isDoubtful { song.append(note(LyricCheck.doubt, warning: true)) } else if let text = lyrics.text { song.append(note(text)) }
            }
        } else {
            let left = track.summary.remaining ?? 0
            song.append(textLabel("\(left) \(left == 1 ? "word" : "words") to review"))
        }
        if track.canCompareSource == true {
            let shown = track.timingSource == "observation"
            song.append(button(shown ? "Use Reconstructed Performance" : "Use Original Recognised Timings") { [weak self] in
                self?.change("timing-source", ["source": .string(shown ? "performance" : "observation")])
            })
        }
        append(pane, section(track.summary.name, song), section("Highlighting", [highlighting(track)],
            footer: "Finer resolution falls back to the next supported level when it is not available for this song."))

        let passages: [(String, (LyricWord) -> Bool)] = [
            ("Heard differently", { $0.heard != nil }), ("Without timing", { $0.timing_reliable == false }),
            ("Provisional timings", { $0.timingStatus == "provisional" }), ("Added words", { $0.kind == "added" }),
            ("Repetitions", { $0.kind == "repeated" }), ("Word-only highlighting", { $0.presentation == "word" }),
        ]
        var review = passages.compactMap { title, belongs -> Widget? in
            let found = track.words.indices.filter { belongs(track.words[$0]) }
            guard !found.isEmpty else { return nil }
            return group("\(title) (\(found.count))", found.prefix(24).map { index in
                let word = track.words[index]
                let item = button("\(word.text)\(word.heard.map { " · heard “\($0)”" } ?? "") · \(clock(word.start))") { [weak self] in self?.selectWord(index) }
                gtk_widget_add_css_class(item, "flat")
                return item
            } + (found.count > 24 ? [note("The first 24 are listed.")] : []))
        }
        if let heard = track.summary.performance?.lyrics?.unwritten, !heard.isEmpty {
            review.append(group("Heard, but not in the lyrics (\(heard.count))", heard.prefix(24).map { word in
                let item = button("\(word.text) · \(clock(word.start))") { [weak self] in self?.scrub(word.start, centre: true) }
                gtk_widget_add_css_class(item, "flat")
                return item
            }))
        }
        if let lines = track.summary.performance?.lyrics?.omitted, !lines.isEmpty { review.append(group("Lines not found in the recording (\(lines.count))", lines.prefix(24).map { note($0) })) }
        if !review.isEmpty { append(pane, section("Review passages", review)) }

        var inspection: [Widget] = []
        for stage in track.summary.stages ?? [] {
            let counts = [stage.words.map { "\($0) words" }, stage.wordsWithSounds.map { "\($0) with sounds" }, stage.events.map { "\($0) events" }].compactMap { $0 }
            inspection.append(textLabel("\(stage.title) · \(stage.statusText)", wrap: true))
            let detail = ([stage.detail] + counts).filter { !$0.isEmpty }.joined(separator: " · ")
            if !detail.isEmpty { inspection.append(note(detail, warning: stage.fellShort)) }
        }
        if let sources = track.summary.acousticSources, !sources.isEmpty {
            inspection.append(note("Sources · " + sources.map { "\($0.id) (\($0.origin))" }.joined(separator: " · ")))
        }
        if let warnings = track.summary.acousticWarnings, !warnings.isEmpty {
            inspection.append(group("Review stem sources", warnings.map { note($0, warning: true) }))
        }
        if !inspection.isEmpty { append(pane, section("Inspection", inspection, footer: track.summary.stageSummary)) }
        return pane
    }

    /// How finely the prepared song highlights. The timing below it stays as it is.
    func highlighting(_ track: Track) -> Widget {
        let modes: [(key: String, title: String)]
        let selected: String
        if let pilot = track.acousticPilot, pilot.status == "ready" {
            modes = [("word", "Word"), ("syllable", "Syllable"), ("sound", "Sound group"), ("adaptive", "Automatic adaptive")]
            selected = pilot.mode ?? "adaptive"
        } else if track.generatedTimeline == true {
            modes = ["adaptive", "phrase", "word", "syllable", "progressive"].map { ($0, $0.capitalized) }
            selected = track.karaokeMode ?? "adaptive"
        } else {
            return textLabel("Highlighting · \((track.karaokeMode ?? "word").capitalized)")
        }
        return field("Highlighting", menu(modes, selected: selected) { [weak self] mode in onGTK { self?.setPresentation(mode) } })
    }
}
