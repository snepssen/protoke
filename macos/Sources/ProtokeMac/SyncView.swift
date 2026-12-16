import SwiftUI
import ProtokeCore

struct SyncView: View {
    @Bindable var studio: StudioModel

    @State private var showLivePreview = true
    @State private var showPhoneticReview = false

    var body: some View {
        if let track = studio.track, studio.canReviewTiming {
            ViewThatFits(in: .vertical) {
                workspace(track, preview: showLivePreview)
                ScrollView { workspace(track, preview: showLivePreview) }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PageHeading(title: "Recognise lyrics", subtitle: "Prepare the performance and timing for karaoke.")
                    StudioCard(title: "Recognition") { JobProgress(studio: studio) }
                }
                .padding(24)
            }
        }
    }

    private func workspace(_ track: Track, preview: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(track.summary.name).font(.title3.weight(.semibold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let job = studio.job, job.review.count > 1 {
                    Menu("Songs") {
                        ForEach(job.review.indices, id: \.self) { index in
                            if let review = job.review[index], review.error == nil, review.output != nil {
                                let count = review.remaining ?? 0
                                Button("\(review.name) · \(count) pending") {
                                    Task { await studio.openTrack(index) }
                                }
                            }
                        }
                    }
                    .disabled(studio.working)
                }
                Text(track.summary.performance?.analysis ?? "\(studio.pending) \(studio.pending == 1 ? "word" : "words") to review")
                    .foregroundStyle(.secondary).font(.caption).monospacedDigit()
                Button { showLivePreview.toggle() } label: {
                    Image(systemName: showLivePreview ? "eye.slash" : "eye")
                }
                .help(showLivePreview ? "Hide Live Preview" : "Show Live Preview")
                .accessibilityLabel(showLivePreview ? "Hide Live Preview" : "Show Live Preview")
            }
            playback(track)
            if let sources = track.summary.acousticSources, !sources.isEmpty {
                Text(sources.map { "\($0.id) (\($0.origin))" }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let warnings = track.summary.acousticWarnings, !warnings.isEmpty {
                DisclosureGroup("Review stem sources") {
                    ForEach(warnings, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                }
                .foregroundStyle(.orange)
            }
            if let summary = track.summary.performance {
                HStack(spacing: 10) {
                    Text("\(summary.unresolved) uncertain or absent · \(summary.added ?? 0) added · \(summary.repeated ?? 0) repeated · \(summary.fragments ?? 0) vocal fragments")
                        .font(.caption).foregroundStyle(.secondary)
                    performanceReview(track)
                }
            }
            if preview { LivePreview(studio: studio, track: track).frame(height: 107) }
            timelineEditor(track)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func playback(_ track: Track) -> some View {
        HStack(spacing: 8) {
            Button(studio.playing ? "Pause" : "Play", systemImage: studio.playing ? "pause.fill" : "play.fill") {
                studio.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])
            if track.focus != nil {
                Button("Audition", systemImage: "speaker.wave.2") { studio.togglePlayback(word: true) }
                    .keyboardShortcut("l", modifiers: [.option])
                    .help("Audition the selected word")
            }
            Picker("Playback Speed", selection: $studio.playbackRate) {
                Text("0.5×").tag(Float(0.5))
                Text("1×").tag(Float(1))
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 84)
            if track.vocalPreview {
                Toggle("Isolated vocal", isOn: $studio.vocals)
                    .onChange(of: studio.vocals) { studio.replaceAudio() }
            }
            Spacer(minLength: 0)
            Button("Render Preview", systemImage: "play.rectangle") { Task { await studio.preview() } }
            if studio.songs.indices.contains(studio.trackIndex) {
                Button("Phonetic Review…", systemImage: "waveform.badge.magnifyingglass") { showPhoneticReview = true }
                    .sheet(isPresented: $showPhoneticReview) {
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
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(studio.working)
    }

    private func performanceReview(_ track: Track) -> some View {
        Menu("Review passages") {
            ForEach(["Provisional timings", "Added words", "Repetitions", "Word-only highlighting"], id: \.self) { category in
                let indices = track.words.indices.filter { index in
                    let word = track.words[index]
                    switch category {
                    case "Provisional timings": return word.timingStatus == "provisional"
                    case "Added words": return word.kind == "added"
                    case "Repetitions": return word.kind == "repeated"
                    default: return word.presentation == "word"
                    }
                }
                Menu("\(category) (\(indices.count))") {
                    ForEach(Array(indices.prefix(24)), id: \.self) { index in
                        let word = track.words[index]
                        Button("\(word.text) · \(studioTime(word.start))") {
                            Task { await studio.selectWord(index) }
                        }
                    }
                }.disabled(indices.isEmpty)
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
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 9))
        .disabled(studio.working)
    }

    private var timelineControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text(studioTime(studio.cursor)).font(.system(.caption, design: .monospaced))
                Slider(value: Binding(get: { studio.cursor }, set: { studio.scrub($0, centre: true) }),
                       in: 0...max(studio.duration, 0.001)) {
                    Text("Song position")
                }
                .help("Seek through the whole song and centre the timeline on the playhead.")
                Text(studioTime(studio.duration)).font(.system(.caption, design: .monospaced))
            }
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

private struct LivePreview: View {
    let studio: StudioModel
    let track: Track
    @State private var syllablePreview = true

    var body: some View {
        let active = activeWord
        let line = track.lines.firstIndex(where: { indices in
            if indices.contains(active ?? -1) { return true }
            guard active == nil, let first = indices.first, let last = indices.last,
                  track.words[first].presentation == "phrase" else { return false }
            return track.words[first].start <= studio.cursor && studio.cursor < track.words[last].end
        })
        let highlighted = active.flatMap { index in
            let word = track.words[index]
            return word.timing_reliable != false || word.manual == true || index == track.focus?.index ? index : nil
        }
        let format = track.summary.format == "portrait" ? 9.0 / 16 : 16.0 / 9
        HStack(alignment: .center, spacing: 16) {
            GeometryReader { proxy in
                ZStack {
                    Color.black
                    AsyncImage(url: studio.trackArtwork) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { Color.black }
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                    .overlay(.black.opacity(0.27))
                    if track.settings["waveform"]?.text != "off" { equaliser }
                    if let line {
                        VStack(spacing: 4) {
                            lyricLine(track.lines[line], active: highlighted)
                                .font(.custom(track.settings["font"]?.text ?? "Helvetica Neue", size: min(23, proxy.size.width * 0.071))).bold()
                            if track.lines.indices.contains(line + 1) {
                                lyricLine(track.lines[line + 1], active: nil, inactive: true)
                                    .font(.system(size: min(15, proxy.size.width * 0.055)))
                            }
                        }
                        .multilineTextAlignment(.center)
                        .padding(7)
                        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 5))
                        .frame(maxHeight: .infinity, alignment: track.settings["lyricPosition"]?.text == "center" ? .center : .bottom)
                        .padding(.bottom, 12)
                    }
                }
            }
            .aspectRatio(format, contentMode: .fit)
            .frame(maxHeight: 180)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 7) {
                Label("Live timing preview", systemImage: "rectangle.on.rectangle").font(.headline)
                if track.generatedTimeline == true {
                    Menu {
                        ForEach(["adaptive", "phrase", "word", "syllable", "progressive"], id: \.self) { value in
                            Button(value.capitalized) { Task { await studio.setPresentation(value) } }
                        }
                    } label: { Text("Highlight · \((track.karaokeMode ?? "adaptive").capitalized)") }
                } else if track.karaokeMode == "syllable" || track.karaokeMode == "progressive" {
                    Picker("Highlight", selection: $syllablePreview) {
                        Text("Word").tag(false)
                        Text(track.karaokeMode == "progressive" ? "Progressive syllable" : "Syllable").tag(true)
                    }.pickerStyle(.segmented)
                }
                Text("Render Preview shows the finished face, effects and type.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var activeWord: Int? {
        let time = studio.cursor
        if let focus = track.focus, let timing = studio.timing, (timing.start..<timing.end).contains(time) {
            return focus.index
        }
        return track.words.indices.last(where: { index in
            let word = track.words[index]
            return index != track.focus?.index && time >= word.start && time < word.end
        })
    }

    private func lyricLine(_ line: [Int], active: Int?, inactive: Bool = false) -> some View {
        let current = track.settings["active"]?.text ?? "#FFFFFF"
        let muted = track.settings["inactive"]?.text ?? "#8A99A8"
        let accent = track.settings["accent"]?.text ?? "#FFD400"
        let phrase = !inactive && line.first.map { track.words[$0].presentation == "phrase" } == true
        let parts = line.filter { track.words.indices.contains($0) }.enumerated().map { position, index in
            let word = track.words[index]
            let pad = position == 0 ? "" : " "
            let time = studio.cursor
            func part(_ text: String, _ colour: String) -> AttributedString {
                AttributedString(text, attributes: AttributeContainer.foregroundColor(Color(studioHex: colour)))
            }
            if syllablePreview, !inactive, index == active, let units = word.karaokeUnits, !units.isEmpty,
               index != track.focus?.index || studio.timing == nil || studio.timing?.start == word.start && studio.timing?.end == word.end {
                if let shown = units.first(where: { $0.start <= time && time < $0.end }) {
                    return part(pad + shown.prefix, current) + part(shown.active, accent) + part(shown.suffix, current)
                }
                return part(pad + word.text, current)
            }
            let highlighted = index == active || phrase && word.timing_reliable != false
            return part(pad + word.text, inactive ? muted : highlighted ? accent : current)
        }
        return Text(parts.reduce(into: AttributedString()) { $0.append($1) })
    }

    private var equaliser: some View {
        Canvas { context, size in
            guard let analysis = track.visuals, !analysis.bands.isEmpty, track.equaliserColours.count >= 5 else { return }
            let frame = min(analysis.bands.count - 1, max(0, Int(studio.cursor * analysis.bandRate)))
            let bands = analysis.bands[frame]
            let mask = analysis.vocalBands.flatMap { $0.indices.contains(frame) ? $0[frame] : nil }
            let layout = track.settings["waveform"]?.text ?? "center"
            for (index, band) in bands.enumerated() {
                let colourIndex = role(level: band, index: index, mask: mask, frequencies: analysis.frequencies)
                let paint = GraphicsContext.Shading.color(Color(studioHex: track.equaliserColours[colourIndex]).opacity(0.83))
                let width = size.width / Double(max(1, bands.count * (layout == "center" ? 2 : 1)))
                let height = size.height * 0.17 * band / 100
                if layout == "side" {
                    let step = size.height / Double(max(1, bands.count))
                    let length = size.width * 0.15 * band / 100
                    let rect = CGRect(x: size.width - length, y: Double(index) * step, width: length, height: max(1, step - 1))
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: paint)
                } else {
                    let offsets = layout == "center" ? [bands.count + index, bands.count - 1 - index] : [index]
                    for offset in offsets {
                        let baseline = layout == "center" ? size.height * 0.57 : size.height
                        let rect = CGRect(x: Double(offset) * width, y: baseline - height,
                                          width: max(1, width - 1), height: max(0.5, height))
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: paint)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func role(level: Double, index: Int, mask: Int?, frequencies: [Double]) -> Int {
        if level >= 94 { return 0 }
        if level < 23 { return 4 }
        let frequency = frequencies.indices.contains(index) ? frequencies[index] : 0
        if frequency < 225 { return 1 }
        if let mask { return mask & (1 << index) != 0 ? 2 : 3 }
        return (350...2800).contains(frequency) ? 2 : 3
    }
}
