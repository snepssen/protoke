import AppKit
import AVFoundation
import ProtokeAcoustics
import ProtokeCore
import ProtokePhonetics
import SwiftUI

struct PhoneticReviewView: View {
    let audio: String
    let stem: String?
    let legacy: [LyricWord]
    let generatedReport: String?
    let observedTranscript: String?
    let reload: () -> Void
    let jump: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var lyrics: URL?
    @State private var manifest: URL?
    @State private var model: URL?
    @State private var overrides: URL?
    @State private var transcript: URL?
    @State private var language = "en-us"
    @State private var espeak = Self.installedESpeak
    @State private var useStem = true
    @State private var referenceONNX = false
    @State private var refineEdges = false
    @State private var reconstructPerformance = false
    @State private var showOccurrences = false
    @State private var showEnhancements = false
    @State private var showKaraoke = false
    @State private var karaokeMode = KaraokeTiming.Mode.word
    @State private var karaokeWord: String?
    @State private var syllableEdits: [Int: [KaraokeTiming.Syllable]] = [:]
    @State private var approvedAlternatives: [String: SampleSpan] = [:]
    @State private var rejected = Set<String>()
    @State private var trackActivity = false
    @State private var reviewActions: [String: Int] = [:]
    @State private var lastAction: ContinuousClock.Instant?
    @State private var activeSeconds = 0.0
    @State private var published = false
    @State private var audition: AVAudioPlayer?
    @State private var auditionTask: Task<Void, Never>?
    @State private var curated = Set<String>()
    @State private var approvals: [String: TimingEnhancement.Approval] = [:]
    @State private var category: TimingEnhancement.Review?
    @State private var magnitude = 0
    @State private var task: Task<Void, Never>?
    @State private var runID: UUID?
    @State private var progress = 0.0
    @State private var error: String?
    @State private var result: ReviewResult?
    @State private var flaggedOnly = true

    private struct ReviewResult: Sendable {
        let report: PhoneticAlignment
        let matchedLegacy: Bool
        let elapsed: Duration
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeading(title: "Phonetic Review", subtitle: "Experimental local alignment for \(URL(fileURLWithPath: audio).lastPathComponent)")
            if let result {
                review(result)
            } else {
                Form {
                    fileRow("Plain-text sung lyrics", selection: $lyrics, extensions: ["txt"])
                    fileRow("Acoustic model", selection: $model, extensions: NativeONNXPhonemeModel.isAvailable
                            ? ["mlpackage", "mlmodelc", "mlmodel", "onnx"] : ["mlpackage", "mlmodelc", "mlmodel"],
                            optional: true, allowPackages: true)
                    fileRow(model?.pathExtension.lowercased() == "onnx" ? "IPA vocabulary" : "Model manifest",
                            selection: $manifest, extensions: ["json"])
                    if model?.pathExtension.lowercased() == "onnx" {
                        Text("Pinned IPA model · Int8 · 318 MB · Apache 2.0").font(.caption).foregroundStyle(.secondary)
                        Toggle("Use ONNX reference math", isOn: $referenceONNX)
                    }
                    fileRow("Pronunciation overrides", selection: $overrides, extensions: ["json"], optional: true)
                    fileRow("eSpeak NG executable", selection: $espeak, extensions: [], optional: true)
                    TextField("Default language", text: $language)
                    if stem != nil { Toggle("Analyse isolated vocals", isOn: $useStem) }
                    Toggle("Reconstruct performed occurrences", isOn: $reconstructPerformance)
                    if reconstructPerformance {
                        fileRow("Observed transcript", selection: $transcript, extensions: ["json"], optional: true)
                    }
                    Toggle("Try spectral boundary refinement", isOn: $refineEdges)
                }
                .formStyle(.grouped)
                .disabled(task != nil)
                .frame(minHeight: 290)
            }
            if task != nil {
                ProgressView(value: progress) {
                    Text(progress < 0.1 ? "Preparing pronunciation" : progress < 0.8 ? "Analysing audio"
                         : progress < 0.95 ? "Reconciling phonemes" : "Refining boundaries")
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let task {
                    Button("Cancel Analysis") { task.cancel() }
                } else if let result {
                    Button("New Analysis") {
                        self.result = nil
                        curated = []
                        approvals = [:]
                        approvedAlternatives = [:]
                        rejected = []
                        showOccurrences = false
                        showEnhancements = false
                        showKaraoke = false
                        published = false
                    }
                    if result.report.enhancement != nil && result.matchedLegacy {
                        Button("Save Project Timing") { publish(result.report) }
                            .help("Save a separate timing report for live preview and export.")
                    }
                    Button("Save Report…") { save(result.report) }
                    Menu("Activity") {
                        Toggle("Record local review activity", isOn: $trackActivity)
                        Button("Save Review Activity…") { saveActivity() }.disabled(reviewActions.isEmpty)
                    }
                } else {
                    Button("Analyse") { analyse() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(lyrics == nil || manifest == nil || model == nil
                                  || (overrides == nil && espeak == nil) || language.isEmpty)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 640, minHeight: 470)
        .onAppear {
            transcript = observedTranscript.map { URL(fileURLWithPath: $0) }
            reopenPublished()
            if result == nil, let generatedReport {
                do {
                    let report = try PhoneticAlignment.read(Data(contentsOf: URL(fileURLWithPath: generatedReport)))
                    result = ReviewResult(report: report, matchedLegacy: !sourceIndex(report).isEmpty, elapsed: .zero)
                    showOccurrences = true
                } catch { self.error = error.localizedDescription }
            }
        }
        .onDisappear {
            task?.cancel()
            runID = nil
            auditionTask?.cancel()
            audition?.stop()
        }
    }

    private func fileRow(_ name: String, selection: Binding<URL?>, extensions: [String], optional: Bool = false,
                         allowPackages: Bool = false) -> some View {
        LabeledContent(name) {
            HStack {
                if let selected = selection.wrappedValue {
                    Text(selected.lastPathComponent).lineLimit(1).help(selected.path)
                    if optional {
                        Button("Clear", systemImage: "xmark.circle") { selection.wrappedValue = nil }
                            .labelStyle(.iconOnly)
                    }
                }
                Button("Choose…") {
                    if let path = FilePicker.choose(extensions, allowPackages: allowPackages).first {
                        let url = URL(fileURLWithPath: path)
                        guard extensions.isEmpty || extensions.contains(url.pathExtension.lowercased()) else {
                            error = "Choose a file ending in \(extensions.joined(separator: ", "))."
                            return
                        }
                        error = nil
                        selection.wrappedValue = url
                    }
                }
                .accessibilityLabel("Choose \(name)")
            }
        }
    }

    private func review(_ result: ReviewResult) -> some View {
        let report = result.report
        let summary = report.summary
        let decisions = Dictionary(uniqueKeysWithValues: (report.performance?.words ?? []).map { ($0.id, $0) })
        let enhancements = Dictionary(uniqueKeysWithValues: (report.enhancement?.words ?? []).map { ($0.id, $0) })
        let rows = zip(report.lyrics.words, report.lines.flatMap(\.words)).filter { source, alignment in
            !flaggedOnly || (decisions[source.id].map { $0.accepted == nil || $0.status == .ambiguous } ?? !alignment.review.isEmpty)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(summary.alignedWords)/\(summary.processedWords) words · \(summary.alignedSyllables) syllables · \(summary.alignedPhones) phones")
                .font(.headline)
            Text("\(summary.reviewWords) to review · \(summary.relocatedWords) ASR disagreements · \(summary.unassignedEvents) unassigned events")
                .font(.callout).foregroundStyle(.secondary)
            Text("\(report.model.id) \(report.model.revision) · \(formatted(result.elapsed))")
                .font(.caption).foregroundStyle(.secondary)
            if !result.matchedLegacy {
                Text("The supplied words differ from Sync. The review could not attach Sync timing to this text.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let performance = report.performance {
                let repeated = performance.events.count { $0.kind == .repeated }
                let added = performance.events.count { $0.kind == .added }
                let omitted = performance.words.count { $0.status == .omissionCandidate }
                let unknown = performance.events.count { $0.kind == .unidentified || $0.kind == .possibleEcho }
                Text("\(performance.candidateWords) proposed · \(performance.acceptedWords) accepted · \(performance.reviewWords) to review")
                Text("\(repeated) repeats · \(added) additions · \(omitted) possible omissions · \(unknown) uncertain events")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Review view", selection: Binding(get: { showKaraoke ? 3 : showEnhancements ? 2 : showOccurrences ? 1 : 0 }, set: {
                    showOccurrences = $0 == 1
                    showEnhancements = $0 == 2
                    showKaraoke = $0 == 3
                })) {
                    Text("Written words").tag(0)
                    Text("Performed events").tag(1)
                    if report.enhancement != nil { Text("Timing changes").tag(2) }
                    if report.enhancement != nil, result.matchedLegacy { Text("Karaoke syllables").tag(3) }
                }.pickerStyle(.segmented)
            }
            if showKaraoke {
                karaokeReview(report)
            } else if showEnhancements, let enhancement = report.enhancement {
                enhancementReview(enhancement, report: report)
            } else if showOccurrences, let performance = report.performance {
                List(performance.events) { event in
                    HStack {
                        Toggle(isOn: Binding(get: { curated.contains(event.id) }, set: { marked in
                            if marked { curated.insert(event.id) } else { curated.remove(event.id) }
                        })) { Text("Select event") }
                            .labelsHidden()
                        timingRow("\(event.text ?? "Acoustic event") · \(occurrenceLabel(event))",
                                  span: event.span, rate: report.sampleRate)
                    }
                }.frame(minHeight: 230)
            } else {
            Toggle("Show flagged words only", isOn: $flaggedOnly)
            List(rows, id: \.0.id) { source, word in
                DisclosureGroup {
                    if let overlay = enhancements[source.id], let span = overlay.span, !overlay.syllables.isEmpty {
                        PhoneticSyllablePreview(audio: audio, span: span, rate: report.sampleRate, syllables: overlay.syllables)
                    }
                    if let decision = decisions[source.id] {
                        timingRow("Original ASR", span: decision.originalASR, rate: report.sampleRate)
                        timingRow("Proposed", span: decision.proposed?.span, rate: report.sampleRate)
                        timingRow("Selected", span: decision.accepted?.span, rate: report.sampleRate)
                        ForEach(Array(decision.candidates.enumerated()), id: \.offset) { _, alternative in
                            timingRow(candidateLabel(alternative.path), span: alternative.span, rate: report.sampleRate)
                        }
                        ForEach(report.performance?.events.filter { $0.kind == .repeated && $0.sourceWordIDs.contains(source.id) } ?? []) { event in
                            timingRow("Repeated \(event.unit.rawValue)", span: event.span, rate: report.sampleRate)
                        }
                    }
                    ForEach(word.syllables) { syllable in
                        VStack(alignment: .leading, spacing: 4) {
                            timingRow("Syllable", span: syllable.span, rate: report.sampleRate)
                            if let nucleus = syllable.nucleusSpan {
                                timingRow("Vowel nucleus", span: nucleus, rate: report.sampleRate)
                            }
                            ForEach(syllable.phones) { phone in
                                timingRow(phone.expected.symbol, span: phone.span, rate: report.sampleRate)
                                if let assessment = phone.boundaryAssessment, let proposed = assessment.offset.proposed,
                                   assessment.offset.reason == .sustainedBodyCandidate {
                                    Text("Possible sustain to \(studioTime(Double(proposed) / Double(report.sampleRate)))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        if let decision = decisions[source.id] {
                            timingRow(source.text, span: decision.accepted?.span ?? decision.proposed?.span, rate: report.sampleRate)
                            Text(decisionLabel(decision)).font(.caption).foregroundStyle(.secondary)
                        } else {
                            timingRow(source.text, span: word.span, rate: report.sampleRate)
                        }
                        if decisions[source.id] == nil && !word.review.isEmpty {
                            Text(word.review.map { reason($0, shift: word.anchorShiftSamples, rate: report.sampleRate) }
                                .joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if rows.isEmpty { Text("No words to review").foregroundStyle(.secondary) }
            }
            .frame(minHeight: 230)
            }
        }
    }

    private func sourceIndex(_ report: PhoneticAlignment) -> [String: Int] {
        let tokens = legacy.map { LyricSource($0.text).words }
        let words = report.lyrics.words
        guard tokens.flatMap({ $0.map { $0.text.lowercased() } }) == words.map({ $0.text.lowercased() }) else { return [:] }
        var index = 0
        var ids = [String: Int]()
        for (i, pieces) in tokens.enumerated() {
            if pieces.count == 1 { ids[words[index].id] = i }
            index += pieces.count
        }
        return ids
    }

    private func karaokeReview(_ report: PhoneticAlignment) -> some View {
        let indices = sourceIndex(report)
        let words = (report.enhancement?.words ?? []).filter { word in
            guard let index = indices[word.id], legacy[index].manualUntimed != true,
                  legacy[index].timing_reliable != false || approvals[word.id] == .init(onset: true, offset: true) else { return false }
            return !word.syllables.isEmpty || syllableEdits[index] != nil
        }
        let selected = words.first { $0.id == karaokeWord } ?? words.first
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Highlight in preview and export", selection: $karaokeMode) {
                ForEach(KaraokeTiming.Mode.allCases) { mode in Text(mode.label).tag(mode) }
            }.pickerStyle(.segmented)
            if let selected, let index = indices[selected.id] {
                let baseline = legacy[index]
                let edges = publicationEdges(selected, at: index, rate: report.sampleRate)
                Picker("Word with supported syllables", selection: Binding(get: { selected.id }, set: { karaokeWord = $0 })) {
                    ForEach(words) { word in
                        if let i = indices[word.id] { Text(legacy[i].text).tag(word.id) }
                    }
                }
                SyllableMapEditor(word: legacy[index].text, syllables: selected.syllables, rate: report.sampleRate,
                                  wordStart: edges.start ?? baseline.start, wordEnd: edges.end ?? baseline.end,
                                  current: syllableEdits[index], listen: { start, end in
                    auditionRange(start, end: end)
                }) { value in
                    syllableEdits[index] = value
                    published = false
                }.id(selected.id)
            } else {
                Text("No words have supported syllables for this Sync draft.").foregroundStyle(.secondary)
            }
            Text("\(syllableEdits.count) mapped words · \(published ? "Saved to this project" : "Changes stay in review until saved")")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(minHeight: 230, alignment: .topLeading)
    }

    private func reopenPublished() {
        guard result == nil, FileManager.default.fileExists(atPath: projectReport.path) else { return }
        do {
            let report = try PhoneticAlignment.read(Data(contentsOf: projectReport))
            guard let karaoke = report.karaoke, karaoke.audioSHA256 == (try CoreMLPhonemeModel.modelDigest(audioURL)) else { return }
            let matches = !sourceIndex(report).isEmpty
            guard matches else { return }
            karaokeMode = karaoke.mode
            syllableEdits = Dictionary(grouping: karaoke.words.filter { !$0.syllables.isEmpty }, by: \.index)
                .compactMapValues { $0.first?.syllables }
            approvals = report.enhancement?.approvals ?? [:]
            approvedAlternatives = karaoke.approvedAlternatives ?? [:]
            rejected = Set(karaoke.rejectedWordIDs ?? [])
            curated = Set(report.performance?.curatedOccurrenceIDs ?? [])
            result = ReviewResult(report: report, matchedLegacy: true, elapsed: .zero)
            showKaraoke = true
            published = true
        } catch { self.error = error.localizedDescription }
    }

    private var audioURL: URL { URL(fileURLWithPath: audio).resolvingSymlinksInPath() }
    private var projectReport: URL { audioURL.deletingPathExtension().appendingPathExtension("phonetics.json") }

    private func publicationEdges(_ word: TimingEnhancement.Word, at index: Int, rate: Int) -> (start: Double?, end: Double?) {
        guard legacy[index].manual != true else { return (nil, nil) }
        let rate = Double(rate)
        if let alternative = approvedAlternatives[word.id] {
            return (Double(alternative.start) / rate, Double(alternative.end) / rate)
        }
        let selected = approvals[word.id]
        let start = selected?.onset == true ? word.onset.map { Double($0.sample) / rate } : nil
        let end = selected?.offset == true ? word.offset.map { Double($0.sample) / rate } : nil
        return (start, end)
    }

    private func publish(_ report: PhoneticAlignment) {
        do {
            var value = try report.curatingPerformance(curated).approvingEnhancement(approvals)
            let indices = sourceIndex(report)
            guard !indices.isEmpty, let enhancement = value.enhancement else {
                throw PhoneticError.invalid("The supplied lyrics must match this Sync draft before publishing.")
            }
            let entries: [KaraokeTiming.Word] = try enhancement.words.compactMap { word in
                guard let index = indices[word.id], legacy[index].manualUntimed != true else { return nil }
                let baseline = legacy[index]
                let (start, end) = publicationEdges(word, at: index, rate: report.sampleRate)
                let syllables = syllableEdits[index] ?? []
                guard start != nil || end != nil || !syllables.isEmpty else { return nil }
                return try KaraokeTiming.Word(index: index, text: baseline.text, baseline: [baseline.start, baseline.end],
                                              reliable: baseline.timing_reliable != false, manual: baseline.manual == true,
                                              approvedStart: start, approvedEnd: end, syllables: syllables)
            }
            value.karaoke = try KaraokeTiming(audioSHA256: CoreMLPhonemeModel.modelDigest(audioURL), mode: karaokeMode, words: entries,
                                              rejectedWordIDs: rejected.sorted(), approvedAlternatives: approvedAlternatives)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: projectReport, options: .atomic)
            error = nil
            published = true
            reload()
        } catch { self.error = error.localizedDescription }
    }

    private func auditionRange(_ start: Double, end: Double) {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return }
        record("auditions")
        auditionTask?.cancel()
        audition?.stop()
        guard let player = try? AVAudioPlayer(contentsOf: audioURL) else { return }
        audition = player
        player.currentTime = start
        player.play()
        auditionTask = Task {
            do { try await Task.sleep(for: .seconds(end - start)) } catch { return }
            player.stop()
        }
    }

    private func auditionSpan(_ span: SampleSpan, rate: Int) {
        auditionRange(Double(span.start) / Double(rate), end: Double(span.end) / Double(rate))
    }

    private func record(_ action: String) {
        guard trackActivity else { return }
        let now = ContinuousClock.now
        if let lastAction {
            let interval = lastAction.duration(to: now).components
            activeSeconds += min(30, Double(interval.seconds) + Double(interval.attoseconds) / 1e18)
        }
        lastAction = now
        reviewActions[action, default: 0] += 1
    }

    private func saveActivity() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "protoke-review-activity.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try JSONSerialization.data(withJSONObject: ["reviewActions": reviewActions,
                "secondsBetweenActionsCappedAt30Seconds": activeSeconds], options: [.prettyPrinted, .sortedKeys])
                .write(to: url, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }

    private func enhancementReview(_ enhancement: TimingEnhancement, report: PhoneticAlignment) -> some View {
        let reviewed = enhancement.words.filter { word in
            guard let review = word.review, !rejected.contains(word.id), category == nil || category == review else { return false }
            let milliseconds = correctionMagnitude(word, rate: report.sampleRate)
            switch magnitude {
            case 1: return (1..<100).contains(milliseconds)
            case 2: return (100...500).contains(milliseconds)
            case 3: return milliseconds > 500
            default: return true
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: reviewed.map { ($0.id, $0) })
        let source = Dictionary(uniqueKeysWithValues: report.lyrics.words.map { ($0.id, $0.text) })
        let safe = reviewed.filter { $0.review == .timingImprovement && correctionMagnitude($0, rate: report.sampleRate) <= 100 }
        let preserved = enhancement.words.count { $0.baseline?.span != nil && !$0.changedOnset && !$0.changedOffset }
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(preserved) baseline ranges preserved · \(enhancement.regions.count) review regions · \(approvals.count) approved words")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Picker("Category", selection: $category) {
                    Text("All changes").tag(nil as TimingEnhancement.Review?)
                    ForEach([TimingEnhancement.Review.timingImprovement, .recovery, .relocation, .conflictingEvidence,
                             .possibleOmission, .suspectedTruncation, .unresolved], id: \.self) { category in
                        Text(changeLabel(category)).tag(Optional(category))
                    }
                }
                Picker("Size", selection: $magnitude) {
                    Text("Any size").tag(0)
                    Text("Under 100 ms").tag(1)
                    Text("100–500 ms").tag(2)
                    Text("Over 500 ms").tag(3)
                }
                Spacer()
                Button("Approve Visible Refinements") {
                    for word in safe {
                        approvals[word.id] = .init(onset: word.changedOnset, offset: word.changedOffset)
                    }
                    record("batchApprovals")
                }.disabled(safe.isEmpty)
                if !rejected.isEmpty {
                    Button("Show Rejected") { rejected = [] }
                }
            }
            List {
                ForEach(Array(enhancement.regions.enumerated()), id: \.offset) { _, region in
                    let words = region.wordIDs.compactMap { byID[$0] }
                    if !words.isEmpty {
                        Section {
                            ForEach(words) { word in
                                DisclosureGroup {
                                    timingRow("Original range", span: word.baseline?.span, rate: report.sampleRate)
                                    timingRow("Proposed range", span: word.span, rate: report.sampleRate)
                                    HStack {
                                        if let baseline = word.baseline?.span {
                                            Button("Audition original", systemImage: "play.fill") {
                                                auditionSpan(baseline, rate: report.sampleRate)
                                            }.buttonStyle(.borderless)
                                        }
                                        if let proposed = word.span, proposed != word.baseline?.span {
                                            Button("Audition proposal", systemImage: "play.fill") {
                                                auditionSpan(proposed, rate: report.sampleRate)
                                            }.buttonStyle(.borderless)
                                        }
                                        if let alternative = word.alternative {
                                            Button("Audition alternative", systemImage: "play.fill") {
                                                auditionSpan(alternative, rate: report.sampleRate)
                                            }.buttonStyle(.borderless)
                                        }
                                    }
                                    if let alternative = word.alternative {
                                        timingRow("Alternative", span: alternative, rate: report.sampleRate)
                                    }
                                    let choices = report.performance?.words.first { $0.id == word.id }?.candidates
                                        .filter { $0.path == .retrieval }.map(\.span) ?? []
                                    if word.baseline?.status != .manuallyLocked && word.baseline?.status != .manuallyVerified
                                        && word.baseline?.status != .deliberatelyUntimed {
                                        ForEach(Array(choices.enumerated()), id: \.offset) { index, candidate in
                                            HStack {
                                                Button("Audition candidate \(index + 1)") { auditionSpan(candidate, rate: report.sampleRate) }
                                                Button(approvedAlternatives[word.id] == candidate ? "Clear candidate" : "Approve candidate") {
                                                    selectAlternative(candidate, for: word.id)
                                                }
                                            }.buttonStyle(.borderless)
                                        }
                                        if let alternative = word.alternative, !choices.contains(alternative) {
                                            Button(approvedAlternatives[word.id] == alternative ? "Clear alternative" : "Approve alternative") {
                                                selectAlternative(alternative, for: word.id)
                                            }.buttonStyle(.borderless)
                                        }
                                    }
                                    Button("Reject suggestion") {
                                        rejected.insert(word.id)
                                        approvedAlternatives[word.id] = nil
                                        approvals[word.id] = nil
                                        record("rejections")
                                    }.buttonStyle(.borderless)
                                    if word.baseline?.span != nil {
                                        if word.changedOnset { approvalToggle("Onset", word: word, onset: true, rate: report.sampleRate) }
                                        if word.changedOffset { approvalToggle("Offset", word: word, onset: false, rate: report.sampleRate) }
                                    } else if word.span != nil {
                                        Toggle("Approve recovered range", isOn: Binding(get: { approvals[word.id] != nil }, set: {
                                            approvals[word.id] = $0 ? .init(onset: true, offset: true) : nil
                                            record($0 ? "approvals" : "approvalRemovals")
                                        }))
                                    }
                                    if word.incompleteRecognition {
                                        Text("Some expected phones lack recognition evidence.").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let span = word.span, !word.syllables.isEmpty {
                                        PhoneticSyllablePreview(audio: audio, span: span, rate: report.sampleRate, syllables: word.syllables)
                                    }
                                } label: {
                                    Text("\(source[word.id] ?? word.id) · \(word.review.map(changeLabel) ?? "Preserved")")
                                }
                            }
                        } header: {
                            if let span = region.span {
                                Text(studioTime(Double(span.start) / Double(report.sampleRate)))
                            }
                        }
                    }
                }
            }
            .overlay { if reviewed.isEmpty { Text("No matching timing changes").foregroundStyle(.secondary) } }
            .frame(minHeight: 230)
        }
    }

    private func correctionMagnitude(_ word: TimingEnhancement.Word, rate: Int) -> Int {
        guard let baseline = word.baseline?.span, let proposed = word.alternative ?? word.span else { return 0 }
        let samples = max(abs(proposed.start - baseline.start), abs(proposed.end - baseline.end))
        return Int(Double(samples) * 1000 / Double(rate))
    }

    private func selectAlternative(_ span: SampleSpan, for id: String) {
        let remove = approvedAlternatives[id] == span
        approvedAlternatives[id] = remove ? nil : span
        approvals[id] = nil
        record(remove ? "approvalRemovals" : "alternativeApprovals")
    }

    private func approvalToggle(_ title: String, word: TimingEnhancement.Word, onset: Bool, rate: Int) -> some View {
        let edge = onset ? word.onset : word.offset
        let before = onset ? word.baseline?.span?.start : word.baseline?.span?.end
        var delta = 0
        if let edge, let before { delta = Int((Double(edge.sample - before) * 1000 / Double(rate)).rounded()) }
        let detail = edge?.provenance == .spectralRefinement ? "spectral" : "phonetic"
        return Toggle("Approve \(title.lowercased()) · \(delta > 0 ? "+" : "")\(delta) ms · \(detail)", isOn: Binding(get: {
            onset ? approvals[word.id]?.onset == true : approvals[word.id]?.offset == true
        }, set: { enabled in
            var value = approvals[word.id] ?? .init(onset: false, offset: false)
            if onset { value.onset = enabled } else { value.offset = enabled }
            approvals[word.id] = value.onset || value.offset ? value : nil
            if enabled { approvedAlternatives[word.id] = nil }
            record(enabled ? "approvals" : "approvalRemovals")
        }))
    }

    private func changeLabel(_ category: TimingEnhancement.Review) -> String {
        switch category {
        case .timingImprovement: "Boundary refinement"
        case .recovery: "Recovered word"
        case .relocation: "Substantial disagreement"
        case .conflictingEvidence: "Competing evidence"
        case .possibleOmission: "Possible omission"
        case .suspectedTruncation: "Possible truncation"
        case .unresolved: "Unresolved"
        }
    }

    private func candidateLabel(_ path: PerformanceCandidate.Path) -> String {
        switch path {
        case .global: "Global acoustic candidate"
        case .regional: "Regional acoustic candidate"
        case .asr: "ASR candidate"
        case .manual: "Manual lock"
        case .spectral: "Spectral candidate"
        case .retrieval: "Recovered candidate for audition"
        }
    }

    private func occurrenceLabel(_ event: PerformedOccurrence) -> String {
        switch event.kind {
        case .matched: "Matched"
        case .partial: "Partial"
        case .repeated: "Repeated \(event.unit.rawValue)"
        case .added: "Added"
        case .unidentified: "Unidentified"
        case .possibleEcho: "Possible echo"
        }
    }

    private func decisionLabel(_ decision: PerformanceDecision) -> String {
        if decision.reasons.contains(.manualLock) { return "Manual lock" }
        if decision.reasons.contains(.asrFallback) { return "ASR retained" }
        if decision.reasons.contains(.outsideAnchorWindow) { return "Global proposal outside the regional window" }
        switch decision.status {
        case .matched: return decision.accepted == nil ? "Candidate for review" : "Accepted"
        case .partial: return "Partial acoustic support"
        case .incompleteRecognition: return "Incomplete phoneme recognition"
        case .suspectedTruncation: return "Possible abrupt truncation"
        case .unresolved: return "Unresolved"
        case .omissionCandidate: return "Possible omission"
        case .ambiguous: return "Competing locations"
        }
    }

    private func timingRow(_ label: String, span: SampleSpan?, rate: Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            if let span {
                let seconds = Double(span.start) / Double(rate)
                Button(studioTime(seconds), systemImage: "location") {
                    record("syncJumps")
                    dismiss()
                    jump(seconds)
                }
                .buttonStyle(.borderless)
                .help("Jump to onset in Sync")
                .monospacedDigit()
            } else {
                Text("Unresolved").foregroundStyle(.secondary).font(.caption)
            }
        }
    }

    private func analyse() {
        guard let lyrics, let manifest, let model else { return }
        let overrideFile = overrides
        let observedTranscript = transcript
        let reconstructPerformance = reconstructPerformance
        let referenceONNX = referenceONNX
        let espeak = espeak
        let language = language
        let audioURL = URL(fileURLWithPath: audio)
        let stemURL = useStem ? stem.map { URL(fileURLWithPath: $0) } : nil
        let refineEdges = refineEdges
        let legacy = legacy
        let id = UUID()
        runID = id
        progress = 0
        error = nil
        task = Task {
            let worker = Task.detached(priority: .userInitiated) {
                let started = ContinuousClock.now
                let source = LyricSource(try String(contentsOf: lyrics, encoding: .utf8))
                let entries = try overrideFile.map {
                    try JSONDecoder().decode([String: PronunciationOverride].self, from: Data(contentsOf: $0))
                } ?? [:]
                let spoken = try preparePronunciations(for: source, language: language, overrides: entries,
                                                       using: espeak.map(ESpeakPhonemizer.init(executable:)))
                guard spoken.contains(where: { !$0.variants.isEmpty }) else {
                    throw PhoneticError.invalid("Supply phoneme pronunciations or select an eSpeak NG executable.")
                }
                let cache = URL.cachesDirectory.appendingPathComponent("protoke/recognition/posteriors")
                let recognizer: any AcousticInference
                if model.pathExtension.lowercased() == "onnx" {
                    recognizer = NativeONNXPhonemeModel(model: model, vocabulary: manifest, cache: cache,
                                                       graph: referenceONNX ? .reference : .optimized)
                } else {
                    let description = try CoreMLPhonemeManifest.read(from: manifest)
                    recognizer = CoreMLPhonemeModel(model: model, manifest: description, cache: cache)
                }
                let input = AcousticInput(audio: audioURL, vocalStem: stemURL)
                let inference = try await recognizer.infer(input) { fraction in
                    updateProgress(0.1 + 0.7 * fraction, for: id)
                }
                let evidence = inference.evidence
                let words = source.words
                let candidateWords = legacy.map { LyricSource($0.text).words.map { $0.text.lowercased() } }
                let matched = words.map { $0.text.lowercased() } == candidateWords.flatMap { $0 }
                var anchors = [String: TimingAnchor]()
                var locks = [String: SampleSpan]()
                var baseline = [String: BaselineWordTiming]()
                if matched {
                    var cursor = 0
                    for (pieces, timing) in zip(candidateWords, legacy) {
                        guard !pieces.isEmpty else { continue }
                        let sourceWords = words[cursor..<(cursor + pieces.count)]
                        cursor += pieces.count
                        guard let word = sourceWords.first else { continue }
                        if timing.manualUntimed == true {
                            for part in sourceWords { baseline[part.id] = .init(span: nil, status: .deliberatelyUntimed) }
                            continue
                        }
                        guard timing.timing_reliable != false, 0 <= timing.start, timing.start < timing.end,
                              timing.end <= Double(evidence.sampleCount) / Double(evidence.sampleRate) else { continue }
                        let lo = Int64((timing.start * Double(evidence.sampleRate)).rounded())
                        let hi = Int64((timing.end * Double(evidence.sampleRate)).rounded())
                        if timing.manual == true, lo < hi {
                            locks[word.id] = SampleSpan(start: lo, end: hi)
                            for part in sourceWords.dropFirst() {
                                // The whole manual range belongs to its first source token.
                                baseline[part.id] = .init(span: nil, status: .deliberatelyUntimed)
                            }
                        } else if lo < evidence.sampleCount {
                            anchors[word.id] = TimingAnchor(sample: lo, weight: 0.6, endSample: hi)
                        }
                    }
                }
                let coarse: PhoneticAlignment
                var reconstructionWaveform: PerformanceWaveform?
                if reconstructPerformance {
                    let observed = try observedTranscript.map {
                        try JSONDecoder().decode([ObservedTranscriptWord].self, from: Data(contentsOf: $0))
                    } ?? []
                    let waveform = try RepetitionAudio.prepare(input)
                    reconstructionWaveform = waveform
                    coarse = try PerformanceAligner().align(lyrics: source, pronunciations: spoken, evidence: evidence,
                        anchors: anchors, locks: locks, transcript: observed,
                        phonemizer: espeak.map(ESpeakPhonemizer.init(executable:)),
                                                               waveform: waveform, evidenceKey: inference.cacheKey,
                        improvedDisplacement: true, repeatSearch: .acoustic, missingSuggestions: true) {
                        updateProgress(0.8 + 0.14 * $0, for: id)
                    }
                } else {
                    coarse = try SequenceAligner().align(lyrics: source, pronunciations: spoken, evidence: evidence,
                                                          anchors: anchors, locks: locks, evidenceKey: inference.cacheKey) {
                        updateProgress(0.8 + 0.14 * $0, for: id)
                    }
                }
                if refineEdges { updateProgress(0.95, for: id) }
                var report = refineEdges ? try Spectrogram.refine(coarse, with: input,
                                                                  policy: reconstructPerformance ? .articulation : .legacy) : coarse
                if reconstructPerformance {
                    report = try TimingEnhancer().enhance(report, baseline: baseline, waveform: reconstructionWaveform)
                }
                return ReviewResult(report: report, matchedLegacy: matched, elapsed: started.duration(to: .now))
            }
            defer { if runID == id { task = nil } }
            do {
                let review = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                if runID == id, !Task.isCancelled { result = review }
            } catch is CancellationError {
                return
            } catch {
                if runID == id { self.error = error.localizedDescription }
            }
        }
    }

    private nonisolated func updateProgress(_ fraction: Double, for id: UUID) {
        Task { @MainActor in
            if runID == id { progress = max(progress, fraction) }
        }
    }

    private func save(_ report: PhoneticAlignment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = URL(fileURLWithPath: audio).deletingPathExtension().lastPathComponent + ".phonetics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let curated = try report.curatingPerformance(curated)
            try encoder.encode(curated.approvingEnhancement(approvals)).write(to: url, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }

    private func formatted(_ interval: Duration) -> String {
        interval.formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
    }

    private func reason(_ reason: WordAlignment.ReviewReason, shift: Int64?, rate: Int) -> String {
        switch reason {
        case .noPronunciation: "No pronunciation"
        case .unsupportedPhone: "Sound outside the model vocabulary"
        case .missingPhone: "Expected sound not placed"
        case .weakRecognition: "Weak acoustic support"
        case .disagreesWithASR:
            "Moved \((Double(shift ?? 0) / Double(rate)).formatted(.number.precision(.fractionLength(2)))) s"
        case .nonLexical: "Vocal effect"
        case .competingPronunciations: "Other pronunciations available"
        }
    }

    private static let installedESpeak = ["/opt/homebrew/bin/espeak-ng", "/usr/local/bin/espeak-ng", Bundle.main.bundlePath + "/Contents/Helpers/espeak-ng"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
        .map { URL(fileURLWithPath: $0) }
}

private struct PhoneticSyllablePreview: View {
    let audio: String
    let span: SampleSpan
    let rate: Int
    let syllables: [TimingEnhancement.Syllable]
    @State private var player: AVAudioPlayer?
    @State private var stop: Task<Void, Never>?

    var body: some View {
        HStack {
            Button("Play syllables", systemImage: "play.fill") { play() }.buttonStyle(.borderless)
            TimelineView(.periodic(from: .now, by: 0.04)) { _ in
                let at = player.map { Int64($0.currentTime * Double(rate)) }
                ForEach(syllables) { syllable in
                    let active = at.map { syllable.span.start <= $0 && $0 < syllable.span.end } == true
                    Text(syllable.phones.map(\.expected.symbol).joined())
                        .monospaced().foregroundStyle(active ? Color.accentColor : Color.secondary)
                }
            }
        }
        .onDisappear { stop?.cancel(); player?.stop() }
    }

    private func play() {
        stop?.cancel()
        player?.stop()
        guard let preview = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: audio)) else { return }
        preview.currentTime = Double(span.start) / Double(rate)
        player = preview
        preview.play()
        stop = Task {
            do { try await Task.sleep(for: .seconds(Double(span.duration) / Double(rate))) }
            catch { return }
            player?.stop()
            player = nil
        }
    }
}
