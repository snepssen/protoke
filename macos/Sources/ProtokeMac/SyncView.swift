import SwiftUI
import ProtokeCore

struct SyncView: View {
    enum Part { case editor, inspector }

    @Bindable var studio: StudioModel
    var part: Part = .editor
    @State private var showPhoneticReview = false

    var body: some View {
        if let track = studio.track, studio.canReviewTiming {
            switch part {
            case .editor: editor(track)
            case .inspector: inspector(track)
            }
        } else {
            ContentUnavailableView {
                Label(part == .editor ? "Timing appears after preparation" : "Sync", systemImage: "waveform")
            } description: {
                Text(studio.job?.running == true ? "Preparation is running. Progress is in the toolbar."
                     : "Prepare the queue in Media to review the performed lyric timeline.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: lower pane: the performed lyric timeline

    private func editor(_ track: Track) -> some View {
        let content = VStack(alignment: .leading, spacing: 8) {
            wordActions(track)
            timelineEditor(track)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        return ViewThatFits(in: .vertical) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ScrollView { content }
        }
        .background(StudioStyle.background)
    }

    @ViewBuilder private func wordActions(_ track: Track) -> some View {
        HStack(spacing: 8) {
            if track.focus != nil {
                Button("Audition Word", systemImage: "speaker.wave.2") { studio.togglePlayback(word: true) }
                    .keyboardShortcut("l", modifiers: [.option])
                    .help("Play the selected word with a little context (⌥L)")
            }
            if track.vocalPreview {
                Toggle("Isolated vocal", isOn: $studio.vocals)
                    .onChange(of: studio.vocals) { studio.replaceAudio() }
                    .help("Listen to the vocal stem while timing")
            }
            Spacer(minLength: 0)
            if let focus = track.focus {
                if let previous = studio.previousWordIndex {
                    Button("Previous") { Task { await studio.selectWord(previous) } }
                        .keyboardShortcut(.leftArrow, modifiers: [.option])
                }
                if let pending = track.pendingWord, pending != focus.index {
                    Button("Next Unreviewed") { Task { await studio.selectWord(pending) } }
                }
                Button("Leave Untimed") { Task { await studio.saveWord(untimed: true) } }
                Button(focus.index == track.pendingWord ? "Save & Next" : "Save Timing") {
                    Task { await studio.saveWord(untimed: false) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.rightArrow, modifiers: [.option])
                .disabled(studio.timing?.canSave != true)
            } else if let next = studio.nextPending(after: studio.trackIndex), next != studio.trackIndex {
                Button("Next Song") { Task { await studio.openTrack(next) } }.buttonStyle(.borderedProminent)
            } else if let previous = studio.previousWordIndex {
                Button("Previous Word") { Task { await studio.selectWord(previous) } }
            }
        }
        .controlSize(.small)
        .disabled(studio.working)
    }

    // MARK: inspector: song, review state and highlighting

    private func inspector(_ track: Track) -> some View {
        Form {
            Section {
                if let job = studio.job, job.review.count > 1 {
                    Picker("Song", selection: Binding(get: { studio.trackIndex }, set: { index in
                        Task { await studio.openTrack(index) }
                    })) {
                        ForEach(job.review.indices, id: \.self) { index in
                            if let review = job.review[index], review.error == nil, review.output != nil {
                                Text("\(review.name) · \(review.remaining ?? 0) pending").tag(index)
                            }
                        }
                    }
                    .disabled(studio.working)
                }
                LabeledContent("Timing") {
                    Text(track.summary.performance?.analysis ?? "\(studio.pending) \(studio.pending == 1 ? "word" : "words") to review")
                        .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
                if let summary = track.summary.performance {
                    Text("\(summary.unresolved) uncertain or absent · \(summary.added ?? 0) added · \(summary.repeated ?? 0) repeated · \(summary.fragments ?? 0) vocal fragments")
                        .font(.caption).foregroundStyle(.secondary)
                    if let lyrics = summary.lyrics {
                        if lyrics.isDoubtful { Label(LyricCheck.doubt, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                        else if let text = lyrics.text { Text(text).font(.caption).foregroundStyle(.secondary) }
                    }
                    performanceReview(track)
                }
            } header: { Text(track.summary.name) }
            Section {
                HighlightControl(studio: studio, track: track)
            } header: { Text("Highlighting") } footer: {
                Text("Finer resolution falls back to the next supported level when it is not available for this song. The preview shows the result.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                if studio.songs.indices.contains(studio.trackIndex) {
                    Button("Phonetic Review…", systemImage: "waveform.badge.magnifyingglass") { showPhoneticReview = true }
                }
                if let stages = track.summary.stages, !stages.isEmpty {
                    AnalysisStages(stages: stages, summary: track.summary.stageSummary)
                }
                if let sources = track.summary.acousticSources, !sources.isEmpty {
                    LabeledContent("Sources") {
                        Text(sources.map { "\($0.id) (\($0.origin))" }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                if let warnings = track.summary.acousticWarnings, !warnings.isEmpty {
                    DisclosureGroup("Review stem sources") {
                        ForEach(warnings, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                    }
                    .foregroundStyle(.orange)
                }
            } header: { Text("Inspection") }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .disabled(studio.working)
        .sheet(isPresented: $showPhoneticReview) {
            if studio.songs.indices.contains(studio.trackIndex) {
                let song = studio.songs[studio.trackIndex]
                PhoneticReviewView(audio: song.audio, stem: track.vocalSource ?? song.vocals,
                                   legacy: track.sourceWords ?? track.words, generatedReport: track.analysisReport,
                                   observedTranscript: track.rawTranscript, reload: {
                    Task { await studio.reloadTimingPresentation() }
                }) { sample in
                    studio.scrub(sample, centre: true)
                }
            }
        }
    }

    private func performanceReview(_ track: Track) -> some View {
        Menu("Review passages") {
            ForEach(["Heard differently", "Without timing", "Provisional timings", "Added words", "Repetitions", "Word-only highlighting"], id: \.self) { category in
                let indices = track.words.indices.filter { index in
                    let word = track.words[index]
                    switch category {
                    case "Heard differently": return word.heard != nil
                    case "Without timing": return word.timing_reliable == false
                    case "Provisional timings": return word.timingStatus == "provisional"
                    case "Added words": return word.kind == "added"
                    case "Repetitions": return word.kind == "repeated"
                    default: return word.presentation == "word"
                    }
                }
                Menu("\(category) (\(indices.count))") {
                    ForEach(Array(indices.prefix(24)), id: \.self) { index in
                        let word = track.words[index]
                        Button("\(word.text)\(word.heard.map { " · heard “\($0)”" } ?? "") · \(studioTime(word.start))") {
                            Task { await studio.selectWord(index) }
                        }
                    }
                }.disabled(indices.isEmpty)
            }
            if let heard = track.summary.performance?.lyrics?.unwritten, !heard.isEmpty {
                Menu("Heard, but not in the lyrics (\(heard.count))") {
                    ForEach(Array(heard.prefix(24).enumerated()), id: \.offset) { _, word in
                        Button("\(word.text) · \(studioTime(word.start))") { studio.scrub(word.start, centre: true) }
                    }
                }
            }
            if let lines = track.summary.performance?.lyrics?.omitted, !lines.isEmpty {
                Menu("Lines not found in the recording (\(lines.count))") { ForEach(Array(lines.prefix(24).enumerated()), id: \.offset) { Text($1) } }
            }
            Button("Possible omissions and vocal fragments…") { showPhoneticReview = true }
                .disabled(track.analysisReport == nil)
            if track.canCompareSource == true {
                Divider()
                let showingObservation = track.timingSource == "observation"
                Button(showingObservation ? "Use reconstructed performance" : "Use original recognised timings") {
                    Task { await studio.setTimingSource(showingObservation ? "performance" : "observation") }
                }
            }
        }
    }

    private func timelineEditor(_ track: Track) -> some View {
        VStack(spacing: 8) {
            if let focus = track.focus {
                HStack(spacing: 8) {
                    Text(focus.previous).foregroundStyle(.secondary)
                    Text(focus.text).foregroundStyle(StudioStyle.accent).font(.headline)
                    Text(focus.next).foregroundStyle(.secondary)
                }
                .accessibilityLabel("Selected word \(focus.text)")
            }
            TimingCanvas(studio: studio, track: track)
                .frame(height: 146)
                .accessibilityLabel("Audio and lyrics timeline")
            timelineControls
            if let focus = track.focus, let draft = studio.timing {
                Divider()
                timingControls(track, focus: focus, draft: draft)
            } else if track.canEditWords == true {
                Text("Word review complete. Select a word to adjust it.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(studio.working)
    }

    private var timelineControls: some View {
        VStack(spacing: 8) {
            HStack {
                Slider(value: Binding(get: { log(max(0.001, min(studio.timelineSpan, max(1.001, studio.duration)))) },
                                      set: { studio.timelineSpan = exp($0) }),
                       in: log(min(1, max(studio.duration, 0.001)))...log(max(1.001, studio.duration))) {
                    Text("Visible span")
                }
                Text("\(studio.displaySpan.formatted(.number.precision(.fractionLength(1)))) s")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 42, alignment: .trailing)
                Button("Show Playhead") { studio.timelineCentre = studio.cursor }
                Button(studio.isFittingWord ? "Chosen Zoom" : "Fit Word") {
                    if studio.isFittingWord { studio.useChosenZoom() }
                    else { studio.fitWord() }
                }
                .disabled(studio.timing == nil)
            }
            Text("Drag a word to move it or drag its edges to trim. Selecting another word saves the edit.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func timingControls(_ track: Track, focus: WordFocus, draft: TimingDraft) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TimeEntry(label: "Playhead", time: studio.cursor) { studio.scrub($0, centre: true) }
                Spacer()
                TimeEntry(label: "Start", time: draft.start) {
                    studio.editEdge(start: true, to: $0)
                }
                .disabled(!draft.canSave)
                Spacer()
                TimeEntry(label: "End", time: draft.end) {
                    studio.editEdge(start: false, to: $0)
                }
                .disabled(!draft.canSave)
            }
            .id(focus.index)
            HStack(spacing: 10) {
                Button("Set Start at Playhead") {
                    studio.editEdge(start: true, to: studio.cursor)
                }
                .disabled(!draft.canSave || studio.cursor < draft.low || studio.cursor > draft.end - TimingDraft.minimum)
                Button("Set End at Playhead") {
                    studio.editEdge(start: false, to: studio.cursor)
                }
                .disabled(!draft.canSave || studio.cursor > draft.high || studio.cursor < draft.start + TimingDraft.minimum)
            }
            if focus.leftAnchor != nil || focus.rightAnchor != nil {
                HStack(spacing: 8) {
                    Text(draft.canSave ? "Limits  \(studioTime(draft.low))–\(studioTime(draft.high))"
                         : "No timing gap between these matches.").foregroundStyle(.secondary)
                    if let anchor = focus.leftAnchor, track.words.indices.contains(anchor) {
                        Button("Edit “\(track.words[anchor].text)”") { Task { await studio.selectWord(anchor) } }
                    }
                    if let anchor = focus.rightAnchor, track.words.indices.contains(anchor) {
                        Button("Edit “\(track.words[anchor].text)”") { Task { await studio.selectWord(anchor) } }
                    }
                }
                .font(.caption)
            }
        }
    }

}

private struct TimeEntry: View {
    let label: String
    let time: Double
    let setTime: (Double) -> Void
    @State private var input = ""
    @State private var invalid = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                nudge(-0.05, icon: "minus", direction: "back")
                TextField(label, text: $input)
                    .focused($focused)
                    .labelsHidden()
                    .multilineTextAlignment(.center)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 78)
                    .overlay {
                        if invalid { RoundedRectangle(cornerRadius: 4).strokeBorder(.orange) }
                    }
                    .help("Enter seconds or minutes:seconds, then press Return.")
                    .onSubmit { if commit() { focused = false } }
                    .onKeyPress(.upArrow) { setTime(time + 0.05); input = studioTime(time + 0.05); return .handled }
                    .onKeyPress(.downArrow) { setTime(time - 0.05); input = studioTime(time - 0.05); return .handled }
                nudge(0.05, icon: "plus", direction: "forward")
            }
            .controlSize(.small)
        }
        .onAppear { input = studioTime(time) }
        .onChange(of: time) { if !focused { input = studioTime(time); invalid = false } }
        .onChange(of: focused) { _, editing in
            if !editing {
                if input != studioTime(time) && !invalid { _ = commit() }
                input = studioTime(time)
                invalid = false
            }
        }
    }

    private func nudge(_ offset: Double, icon: String, direction: String) -> some View {
        Button {
            setTime(time + offset)
        } label: { Image(systemName: icon) }
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Move \(label.lowercased()) \(direction) 50 milliseconds")
    }

    private func commit() -> Bool {
        guard let value = parseStudioTime(input) else {
            invalid = true
            return false
        }
        invalid = false
        setTime(value)
        input = studioTime(time)
        return true
    }
}

private struct TimingCanvas: View {
    let studio: StudioModel
    let track: Track
    @State private var drag: Drag?
    private let wordLane: CGFloat = 110

    private enum Target {
        case playhead, start, end, word, select(Int)
    }

    private struct Drag {
        let target: Target
        let window: ClosedRange<Double>
        let start: Double

        func seconds(at x: CGFloat, width: CGFloat) -> Double {
            window.lowerBound + Double(x / width) * (window.upperBound - window.lowerBound)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let window = studio.timelineWindow
            let width = max(1, proxy.size.width)
            let x = coordinate(in: window, width: width)
            Canvas { context, size in
                if let draft = studio.timing {
                    let a = x(draft.start), b = x(draft.end)
                    context.fill(Path(CGRect(x: a, y: 23, width: max(1, b - a), height: wordLane - 23)),
                                 with: .color(StudioStyle.accent.opacity(0.17)))
                    line(context, x(draft.low), 22, wordLane, .white.opacity(0.25), dash: [3, 3])
                    line(context, x(draft.high), 22, wordLane, .white.opacity(0.25), dash: [3, 3])
                    line(context, a, 22, wordLane, StudioStyle.accent)
                    line(context, b, 22, wordLane, StudioStyle.accent)
                }
                drawRuler(context, window: window, width: width, x: x)
                drawWaveform(context, window: window, width: width)
                drawWords(context, window: window, width: width, x: x)
                line(context, x(studio.cursor), 0, size.height, .white.opacity(0.88))
            }
            .background(StudioStyle.background, in: RoundedRectangle(cornerRadius: 7))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    if drag == nil {
                        let target = hit(gesture.startLocation, window: window, x: x)
                        drag = Drag(target: target, window: window, start: studio.timing?.start ?? 0)
                        studio.pause()
                    }
                    guard let drag else { return }
                    let time = drag.seconds(at: gesture.location.x, width: width)
                    switch drag.target {
                    case .playhead: studio.scrub(time)
                    case .start: studio.timing?.moveStart(to: time)
                    case .end: studio.timing?.moveEnd(to: time)
                    case .word:
                        let original = drag.seconds(at: gesture.startLocation.x, width: width)
                        studio.timing?.moveWord(to: drag.start + time - original)
                    case .select: break
                    }
                }
                .onEnded { _ in
                    switch drag?.target {
                    case .select(let index): Task { await studio.selectWord(index) }
                    case .playhead: Task { await studio.commitTimingIfChanged() }
                    default: break
                    }
                    drag = nil
                })
                .accessibilityChildren {
                    ForEach(track.words.indices.filter {
                        let word = track.words[$0]
                        return word.end >= window.lowerBound && word.start <= window.upperBound
                    }, id: \.self) { index in
                        Button("\(track.words[index].text), \(studioTime(track.words[index].start))") {
                            Task { await studio.selectWord(index) }
                        }
                        .accessibilityAddTraits(index == track.focus?.index ? .isSelected : [])
                    }
                }
        }
    }

    private func coordinate(in window: ClosedRange<Double>, width: CGFloat) -> (Double) -> CGFloat {
        { ($0 - window.lowerBound) / (window.upperBound - window.lowerBound) * width }
    }

    private func hit(_ position: CGPoint, window: ClosedRange<Double>, x: (Double) -> CGFloat) -> Target {
        if position.y < 24 { return .playhead }
        if let draft = studio.timing, draft.canSave {
            let start = x(draft.start), end = x(draft.end)
            if position.y < wordLane || end - start >= 28 {
                if abs(position.x - start) <= 6, abs(position.x - start) <= abs(position.x - end) { return .start }
                if abs(position.x - end) <= 6 { return .end }
            }
            if position.y >= wordLane, (start...max(start + 14, end)).contains(position.x) { return .word }
        }
        if position.y >= wordLane, track.canEditWords == true,
           let index = track.words.indices.first(where: { index in
               guard index != track.focus?.index else { return false }
               let word = track.words[index]
               return word.end >= window.lowerBound && word.start <= window.upperBound
                   && (x(word.start)...max(x(word.start) + 2, x(word.end))).contains(position.x)
           }) {
            return .select(index)
        }
        return .playhead
    }

    private func drawWaveform(_ context: GraphicsContext, window: ClosedRange<Double>, width: CGFloat) {
        guard let visual = track.visuals else { return }
        let wave = studio.vocals ? visual.vocalWave ?? visual.wave : visual.wave
        guard !wave.isEmpty else { return }
        let columns = max(1, Int(width / 3))
        let step = (window.upperBound - window.lowerBound) / Double(columns) * visual.waveRate
        let start = window.lowerBound * visual.waveRate
        for column in 0..<columns {
            let low = min(wave.count - 1, Int(start + Double(column) * step))
            let high = min(wave.count - 1, max(low, Int(start + Double(column + 1) * step)))
            let peak = min(1, (wave[low...high].max() ?? 0) / 100)
            let height = max(1, peak * (wordLane - 30))
            let bar = CGRect(x: Double(column) * 3, y: (wordLane + 23 - height) / 2, width: 2, height: height)
            context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(.white.opacity(0.56)))
        }
    }

    private func drawWords(_ context: GraphicsContext, window: ClosedRange<Double>,
                           width: CGFloat, x: (Double) -> CGFloat) {
        for index in track.words.indices where index != track.focus?.index {
            let word = track.words[index]
            guard word.end >= window.lowerBound, word.start <= window.upperBound else { continue }
            let color: Color = word.manual == true ? StudioStyle.accent.opacity(0.40) : .white.opacity(0.16)
            box(context, text: word.text, start: x(word.start), end: x(word.end), width: width, fill: color)
        }
        for word in track.words where word.end >= window.lowerBound && word.start <= window.upperBound {
            for unit in word.karaokeUnits ?? [] where x(unit.start) >= 0 && x(unit.start) <= width {
                line(context, x(unit.start), wordLane - 16, wordLane, .cyan.opacity(0.85))
            }
        }
        if let draft = studio.timing, let focus = track.focus,
           draft.end >= window.lowerBound, draft.start <= window.upperBound {
            box(context, text: focus.text, start: x(draft.start), end: max(x(draft.start) + 14, x(draft.end)),
                width: width, fill: StudioStyle.accent, selected: true)
            for position in [draft.start, draft.end] {
                let dot = CGRect(x: x(position) - 4, y: wordLane - 10, width: 8, height: 8)
                context.fill(Path(ellipseIn: dot), with: .color(StudioStyle.accent))
            }
        }
    }

    private func box(_ context: GraphicsContext, text: String, start: CGFloat, end: CGFloat, width: CGFloat,
                     fill: Color, selected: Bool = false) {
        let left = max(0, start)
        let right = min(width, max(start + 2, end))
        guard right > left else { return }
        let rect = CGRect(x: left + 0.5, y: wordLane + 1, width: right - left, height: 27)
        let shape = Path(roundedRect: rect, cornerRadius: 4)
        context.fill(shape, with: .color(fill))
        if rect.width >= 18 {
            var clipped = context
            clipped.clip(to: shape)
            clipped.draw(Text(text).font(.caption.weight(selected ? .bold : .regular))
                .foregroundStyle(selected ? .black : .white), at: CGPoint(x: left + 5, y: rect.midY), anchor: .leading)
        }
    }

    private func drawRuler(_ context: GraphicsContext, window: ClosedRange<Double>,
                           width: CGFloat, x: (Double) -> CGFloat) {
        let minimumStep = (window.upperBound - window.lowerBound) * 68 / width
        let base = pow(10, floor(log10(minimumStep)))
        let step = ([1.0, 2, 5, 10].first(where: { $0 * base >= minimumStep }) ?? 10) * base
        let first = Int((window.lowerBound / step).rounded(.up))
        let last = Int((window.upperBound / step).rounded(.down))
        guard first <= last else { return }
        for tick in first...last {
            let time = Double(tick) * step
            line(context, x(time), 15, 23, .white.opacity(0.3))
            if x(time) < width - 49 {
                context.draw(Text(studioTime(time)).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary),
                             at: CGPoint(x: x(time) + 3, y: 9), anchor: .leading)
            }
        }
    }

    private func line(_ context: GraphicsContext, _ x: CGFloat, _ top: CGFloat, _ bottom: CGFloat,
                      _ color: Color, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: CGPoint(x: x, y: top))
        path.addLine(to: CGPoint(x: x, y: bottom))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dash))
    }
}

/// Which analysis stages ran for this song, opened by default when one fell short.
private struct AnalysisStages: View {
    let stages: [AnalysisStage]
    let summary: String?
    @State private var expanded: Bool

    init(stages: [AnalysisStage], summary: String?) {
        self.stages = stages
        self.summary = summary
        _expanded = State(initialValue: stages.contains(where: \.fellShort))
    }

    var body: some View {
        DisclosureGroup("Analysis", isExpanded: $expanded) {
            if let summary { Text(summary).font(.caption).foregroundStyle(.secondary) }
            ForEach(stages) { stage in
                LabeledContent {
                    Text(stage.statusText)
                        .foregroundStyle(stage.fellShort ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .multilineTextAlignment(.trailing)
                } label: {
                    Text(stage.title)
                    if !note(stage).isEmpty { Text(note(stage)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func note(_ stage: AnalysisStage) -> String {
        var parts = stage.detail.isEmpty ? [] : [stage.detail]
        if let found = stage.wordsWithSounds, let words = stage.words { parts.append("\(found) of \(words) words have sounds.") }
        return parts.joined(separator: " ")
    }
}
