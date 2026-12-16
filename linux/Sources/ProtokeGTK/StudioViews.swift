import CGtk
import Foundation
import ProtokeCore

extension LinuxStudio {
    func refresh() {
        if stage != .sync { closeLivePreview() }
        playback = nil
        clearBox(steps)
        clearBox(body)
        clearBox(footer)
        timeline = nil
        gtk_widget_set_sensitive(statsButton, api == nil ? 0 : 1)

        for item in Stage.allCases {
            let enabled = api != nil && !locked && (
                item == .files || (item == .look && !songs.isEmpty) ||
                (item == .review && job != nil) || (item == .sync && track != nil && job?.status != "done"))
            append(steps, button(item.rawValue, primary: item == stage, enabled: enabled) { [weak self] in
                if self?.stage != item { self?.changeStage(item) }
            })
        }
        showError(error)
        guard api != nil else {
            append(body, heading(busy ? "Starting the render service" : "Render service unavailable"))
            if busy { append(body, spinner()) }
            return
        }

        if awaitingStatus {
            append(body, heading("Checking the queue"), spinner())
            return
        }
        if let job, job.running {
            progress(job)
            append(footer, button(cancelling ? "Stopping…" : (job.rendering == true ? "Stop Render" : "Stop Processing"),
                                  enabled: !cancelling && !busy) { [weak self] in self?.cancel() })
            return
        }
        if busy, stage == .sync {
            append(body, heading("Working on the queue"), spinner())
            return
        }
        switch stage {
        case .files: filesPage()
        case .look: lookPage()
        case .sync: syncPage()
        case .review: reviewPage()
        }
        if busy { append(footer, spinner()) }
    }

    private func filesPage() {
        append(body, heading("Build your queue"))
        let actions = horizontal()
        append(actions,
               button("Add Audio…", primary: true, enabled: editable && !busy) { [weak self] in
                   guard let self else { return }
                   pick(window, title: "Choose audio", multiple: true, extensions: Self.audio) { [weak self] in
                       self?.addAudio($0)
                   }
               },
               button("Add Folder…", enabled: editable && !busy) { [weak self] in
                   guard let self else { return }
                   pick(window, title: "Choose an audio folder", folders: true) { [weak self] paths in
                       if let path = paths.first { self?.addFolder(path) }
                   }
               })
        append(body, actions)

        if songs.isEmpty {
            append(body, textLabel("Matching artwork and lyric sheets are found beside the audio files."))
        }
        for song in songs {
            let section = vertical(5)
            let title = horizontal()
            let name = heading(song.name, style: "heading")
            gtk_widget_set_hexpand(name, 1)
            let face = toggle("Face", song.face) { [weak self] enabled in
                if let self, let index = songs.firstIndex(where: { $0.id == song.id }) {
                    songs[index].face = enabled
                }
            }
            append(title, name, face, button("Remove", enabled: editable && !busy) { [weak self] in
                self?.songs.removeAll { $0.id == song.id }
                self?.refresh()
            })
            append(section, title)
            append(section, assetRow("Artwork", path: song.cover, choices: Self.images, defaultLabel:
                settings["cover"]?.text == nil ? "Artwork required" : "Using shared artwork") { [weak self] path in
                    if let self, let index = songs.firstIndex(where: { $0.id == song.id }) {
                        songs[index].cover = path
                    }
            })
            append(section, assetRow("Lyrics", path: song.lyrics, choices: Self.lyrics,
                                     defaultLabel: "Use transcription") { [weak self] path in
                if let self, let index = songs.firstIndex(where: { $0.id == song.id }) {
                    songs[index].lyrics = path
                }
            })
            gtk_widget_set_sensitive(section, editable && !busy ? 1 : 0)
            append(body, section, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
        }
        let shared = vertical(6)
        append(shared, heading("Shared files", style: "heading"))
        append(shared, assetRow("Fallback artwork", path: settings["cover"]?.text, choices: Self.images,
                                defaultLabel: "Choose artwork") { [weak self] path in
                    self?.settings["cover"] = path.map(JSONValue.string)
               }, assetRow("Export folder", path: settings["outputDir"]?.text, folders: true,
                           defaultLabel: "Beside each song") { [weak self] path in
                    self?.settings["outputDir"] = path.map(JSONValue.string)
               })
        gtk_widget_set_sensitive(shared, editable && !busy ? 1 : 0)
        append(body, shared)
        if editable {
            append(footer, button("Continue to Look", primary: true, enabled: !songs.isEmpty && !busy) { [weak self] in
                self?.changeStage(.look)
            })
        } else {
            append(footer, button("Edit Queue", enabled: !busy) { [weak self] in self?.reset(keepSongs: true) })
        }
    }

    private func assetRow(_ label: String, path: String?, choices: [String] = [], folders: Bool = false,
                          defaultLabel: String, change: @escaping (String?) -> Void) -> Widget {
        let row = horizontal()
        append(row, textLabel(label), button(path.map(filename) ?? defaultLabel) { [weak self] in
            guard let self else { return }
            pick(window, title: label, folders: folders, extensions: choices) { [weak self] files in
                if let chosen = files.first {
                    change(chosen)
                    self?.refresh()
                }
            }
        })
        if let path {
            gtk_widget_set_tooltip_text(row, path)
            append(row, button("Clear") { [weak self] in change(nil); self?.refresh() })
        }
        return row
    }

    private func lookPage() {
        append(body, heading("Shape the video"))
        let tabs = horizontal(0)
        gtk_widget_add_css_class(tabs, "linked")
        for section in LookSection.allCases {
            append(tabs, button(section.rawValue, primary: section == lookSection, enabled: !busy) { [weak self] in
                guard let self, lookSection != section else { return }
                lookSection = section
                refresh()
            })
        }
        let options = switch lookSection {
        case .lyrics: lyricOptions()
        case .motion: motionOptions()
        case .audio: audioOptions()
        case .music: musicOptions()
        }
        gtk_widget_set_sensitive(options, editable && !busy ? 1 : 0)
        append(body, tabs, options)
        if !editable { append(body, textLabel("This queue has a prepared look. Use Edit Queue to change it.")) }
        let missing = songs.filter { !hasArtwork($0) }.count
        if missing > 0 { append(body, textLabel("Choose artwork for \(missing) \(missing == 1 ? "song" : "songs") in Files.")) }
        if !ffmpeg { append(body, textLabel(defaults["ffmpegHint"]?.text ?? "Install FFmpeg with libass support.")) }
        if editable {
            append(footer, button("Process \(songs.count) \(songs.count == 1 ? "Song" : "Songs")",
                                  primary: true, enabled: ffmpeg && missing == 0 && !songs.isEmpty && !busy) { [weak self] in
                self?.prepare()
            })
        } else {
            append(footer, button("Edit Queue", enabled: !busy) { [weak self] in self?.reset(keepSongs: true) })
        }
    }

    private func syncPage() {
        guard let track, let jobID, let api else {
            append(body, heading("Prepare songs"))
            if let jobID {
                append(body, button("Refresh Status") { [weak self] in self?.poll(jobID, follow: true) })
            } else {
                append(footer, button("Back to Look") { [weak self] in self?.changeStage(.look) })
            }
            return
        }
        let header = horizontal()
        let title = heading(track.summary.name)
        gtk_widget_set_hexpand(title, 1)
        append(header, title, textLabel("\(pending) \(pending == 1 ? "word" : "words") pending in the queue"))
        append(body, header)
        append(body, button("Save Portable Project…") { [weak self] in self?.savePortableProject() })
        if let sources = track.summary.acousticSources, !sources.isEmpty {
            let stems = sources.map { "\($0.id) (\($0.origin))" }.joined(separator: " · ")
            append(body, textLabel(stems, wrap: true),
                   button("Edit Modulation…") { [weak self] in self?.editModulation() },
                   button("Music Preset…") { [weak self] in self?.changeMusicPreset() })
        }
        let source = track.vocalPreview ? "vocals" : "audio"
        playback = SyncPlayback(url: api.media(jobID, trackIndex, source), duration: duration,
                                position: cursor, rate: playbackRate)
        timeline = SyncTimeline(studio: self, track: track)
        if let timeline { append(body, timeline.view) }
        if let focus = track.focus {
            if focus.index > 0 {
                append(footer, button("Previous Word") { [weak self] in self?.selectWord(focus.index - 1) })
            }
            if let pendingWord = track.pendingWord, pendingWord != focus.index {
                append(footer, button("Next Unreviewed") { [weak self] in self?.selectWord(pendingWord) })
            }
            append(footer, button("Leave Untimed") { [weak self] in self?.saveWord(untimed: true) },
                   button("Save & Next", primary: true, enabled: timing?.canSave == true) { [weak self] in
                       self?.saveWord(untimed: false)
                   })
        } else if let next = job?.review.firstIndex(where: { ($0?.remaining ?? 0) > 0 }) {
            append(footer, button("Next Song", primary: true) { [weak self] in self?.openTrack(next) })
        }
        append(footer, button("Review Queue") { [weak self] in self?.changeStage(.review) })
    }

    private func reviewPage() {
        append(body, heading("Review & Export"))
        guard let job else { return }
        if job.status == "cancelled" { append(body, textLabel("Render stopped. Completed videos were kept.")) }
        if job.status == "prepareCancelled" { append(body, textLabel("Preparation stopped.")) }
        for (index, item) in job.review.enumerated() {
            guard let item else { continue }
            let row = vertical(5)
            append(row, heading(item.name, style: "heading"))
            if let error = item.error { append(row, textLabel(error, wrap: true)) }
            if let output = item.output {
                append(row, textLabel(output, wrap: true))
                if item.state == "exported" {
                    append(row, button("Open Video") { [weak self] in self?.openURL(URL(fileURLWithPath: output)) })
                } else if item.state == "skipped" {
                    append(row, textLabel("Skipped"))
                } else if needsChoice(index), exportIndices.contains(index) {
                    append(row, field("Existing video", menu([("", "Choose…"), ("keep", "Keep Both"),
                        ("replace", "Replace"), ("skip", "Skip")], selected: choices[index] ?? "") { [weak self] selection in
                        self?.choices[index] = selection.isEmpty ? nil : selection
                        // Update the footer after the picker has finished emitting its signal.
                        onGTK { self?.refresh() }
                    }))
                }
                if let count = item.remaining, count > 0 {
                    append(row, button("Review \(count) \(count == 1 ? "word" : "words")") { [weak self] in
                        self?.openTrack(index)
                    })
                } else if item.state == "ready" {
                    append(row, button("Inspect Timing") { [weak self] in self?.openTrack(index) })
                }
            } else if item.state == "queued" {
                append(row, textLabel("Waiting to process"))
            }
            append(body, row, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
        }

        if job.review.contains(where: { $0?.state == "queued" || $0?.state == "failedPrepare" }) {
            append(footer, button("Resume or Retry Processing", enabled: !busy) { [weak self] in self?.retryPreparation() })
        }
        if !failedOutputs.isEmpty {
            append(footer, toggle("Retry failed exports", retryExports) { [weak self] enabled in
                self?.retryExports = enabled
                onGTK { self?.refresh() }
            })
        }
        if !exportIndices.isEmpty {
            let count = exportIndices.filter { choices[$0] != "skip" }.count
            let ready = exportIndices.allSatisfy { !needsChoice($0) || choices[$0] != nil }
            let title = count == 0 ? "Skip Conflicts" : "Export \(count) \(count == 1 ? "Video" : "Videos")"
            append(footer, button(title, primary: true, enabled: ready && !busy) { [weak self] in self?.export() })
        } else {
            append(footer, button("New Queue", enabled: !busy) { [weak self] in self?.reset(keepSongs: false) })
        }
    }

    private func progress(_ job: Job) {
        append(body, heading(job.rendering == true ? "Exporting videos" : "Processing songs"))
        let bar = gtk_progress_bar_new()!
        let total = max(1, job.review.count)
        let fraction = (Double(job.itemIndex) + job.progress) / Double(total)
        gtk_progress_bar_set_fraction(gtkOpaque(bar), min(1, max(0, fraction)))
        append(body, textLabel("\(job.stage.capitalized) · Song \(job.itemIndex + 1) of \(total) · \(job.current)"), bar)
        for line in job.log.suffix(4) { append(body, textLabel(line, wrap: true)) }
    }

    private func spinner() -> Widget {
        let widget = gtk_spinner_new()!
        gtk_widget_set_halign(widget, GTK_ALIGN_START)
        gtk_spinner_start(gtkOpaque(widget))
        return widget
    }

    private func filename(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

}
