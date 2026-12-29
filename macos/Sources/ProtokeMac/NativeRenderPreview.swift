import AVFoundation
import MetalKit
import ProtokeComposition
import ProtokeCore
import ProtokeMetal
import SwiftUI

struct NativePreviewRecipe: Decodable {
    let composition: Composition?
    let audio: String?
    let position: Double?
    let fallback: String?
}

/// The one compositor behind the permanent preview. It is replaced only when
/// the composition recipe changes; playback, seeking and workspace changes
/// reuse it. Export reads the same recipe through `protokerender`.
@MainActor
@Observable
final class RenderProof {
    var compositor: MetalCompositor
    /// Bumped on every recipe change so the surface redraws a paused frame.
    private(set) var generation = 0
    private static var testFailure = ProcessInfo.processInfo.environment["PROTOKE_TEST_PREVIEW_FAILURE"] == "1"

    init?(_ recipe: NativePreviewRecipe) throws {
        guard let composition = recipe.composition, let audio = recipe.audio else { return nil }
        if Self.testFailure {
            Self.testFailure = false
            throw RenderFailure.unavailable("Injected preview initialisation failure.")
        }
        compositor = try MetalCompositor(composition: composition,
                                         baseURL: URL(fileURLWithPath: audio).deletingLastPathComponent())
    }

    func replaceComposition(_ recipe: NativePreviewRecipe) throws {
        guard let composition = recipe.composition, let audio = recipe.audio else {
            throw RenderFailure.unavailable(recipe.fallback ?? "The revised composition is unavailable.")
        }
        compositor = try MetalCompositor(composition: composition,
                                         baseURL: URL(fileURLWithPath: audio).deletingLastPathComponent())
        generation += 1
        Self.releaseFreedMemory()
    }

    /// A replaced compositor frees its libass caches and tracks, but the
    /// allocator keeps those pages counted against the app until asked.
    /// Ask once the view has moved to the new compositor.
    private static var relief: Task<Void, Never>?
    private static func releaseFreedMemory() {
        relief?.cancel()
        // Detached: the allocator call must not inherit main-actor isolation.
        relief = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}

struct DirectorResponse: Decodable {
    let settings: StudioSettings
    let plan: String?
}

/// The permanent composition preview: actual output geometry, letterboxed,
/// never stretched. Before preparation it shows a labelled layout sketch.
struct PreviewStage: View {
    @Bindable var studio: StudioModel

    var body: some View {
        ZStack {
            Color.black
            if let proof = studio.gpuProof {
                let composition = proof.compositor.composition
                MetalSurface(proof: proof, studio: studio)
                    .aspectRatio(Double(composition.width) / Double(composition.height), contentMode: .fit)
                    .overlay { FocusHandles(studio: studio) }
                    .accessibilityLabel("Composition preview")
                    .accessibilityValue(composition.activeCue(at: Int64(studio.cursor * 1_000_000))?.activeText ?? "")
            } else if studio.track != nil, let fallback = studio.proofFallback {
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.dashed").font(.largeTitle).foregroundStyle(.secondary)
                    Text(fallback).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        Button("Render Proof Clip") { Task { await studio.renderProofClip() } }
                        Button("Retry Live Preview") { Task { await studio.refreshPreview() } }
                    }
                }
                .padding(30)
                .frame(maxWidth: 440)
            } else if !studio.songs.isEmpty {
                CompositionPreview(studio: studio) { FocusHandles(studio: studio) }
                    .overlay(alignment: .topLeading) {
                        Text(studio.job?.running == true ? "Preparing · the rendered composition appears when it finishes"
                             : "Layout sketch · the rendered composition appears after preparation")
                            .font(.caption).padding(6)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(10)
                    }
            } else {
                ContentUnavailableView {
                    Label("Add a song", systemImage: "music.note")
                } description: {
                    Text("Drop a song, its stems or a saved Protoke project here. Artwork and lyrics with the song's name are found beside it.")
                } actions: {
                    Button("Add Song / Stems…") { studio.importFiles() }
                    .buttonStyle(.borderedProminent)
                }
                .environment(\.colorScheme, .dark)
            }
            if studio.previewLoading {
                ProgressView().controlSize(.small).padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .accessibilityLabel("Updating preview")
            }
            if let issue = studio.previewIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).padding(6)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(.orange).textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .clipped()
    }
}

/// Play, pause, seek, scrub and speed for the one studio clock. Sync and
/// the visual workspaces share it, so the position survives a change of
/// workspace.
struct TransportBar: View {
    @Bindable var studio: StudioModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                studio.togglePlayback()
            } label: {
                Image(systemName: studio.playing ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help(studio.playing ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(studio.playing ? "Pause" : "Play")
            Text(studioTime(studio.cursor)).font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Slider(value: Binding(get: { studio.cursor }, set: { studio.scrub($0) }),
                   in: 0...max(studio.duration, 0.001))
            .controlSize(.small)
            .accessibilityLabel("Song position")
            Text(studioTime(studio.duration)).font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Picker("Speed", selection: $studio.playbackRate) {
                Text("0.5×").tag(Float(0.5))
                Text("0.75×").tag(Float(0.75))
                Text("1×").tag(Float(1))
            }
            .labelsHidden().fixedSize().controlSize(.small)
            .help("Playback speed")
            Picker("Preview resolution", selection: $studio.previewScale) {
                Text("Automatic").tag(0.0)
                Text("Full").tag(1.0)
                Text("Half").tag(0.5)
                Text("Quarter").tag(0.25)
            }
            .labelsHidden().fixedSize().controlSize(.small)
            .help("Preview resolution. Automatic draws more coarsely while playing when this computer cannot keep up. Exports are always full size.")
            Button {
                studio.toggleFocusPreview()
            } label: {
                Image(systemName: studio.focusPreview ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
            }
            .help(studio.focusPreview ? "Exit full-screen preview (Esc)" : "Full-screen preview (⌃⌘F)")
            .keyboardShortcut("f", modifiers: [.command, .control])
            .accessibilityLabel(studio.focusPreview ? "Exit full-screen preview" : "Full-screen preview")
            .disabled(studio.gpuProof == nil)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .disabled(studio.track == nil || studio.job?.running == true)
    }
}

private struct MetalSurface: NSViewRepresentable {
    let proof: RenderProof
    let studio: StudioModel

    func makeNSView(context: Context) -> Surface {
        let surface = Surface(frame: .zero, device: proof.compositor.device)
        surface.framebufferOnly = true
        surface.colorPixelFormat = .bgra8Unorm
        surface.autoResizeDrawable = false
        surface.enableSetNeedsDisplay = true
        surface.isPaused = true
        return surface
    }

    func updateNSView(_ surface: Surface, context: Context) {
        surface.player = studio.player
        surface.compositor = proof.compositor
        surface.generation = proof.generation
        surface.intensity = studio.intensity
        surface.detail = studio.previewScale
        surface.parkedTime = Int64(studio.cursor * 1_000_000)
        surface.suspended = studio.job?.running == true
        surface.report = { message in Task { @MainActor in studio.previewIssue = message } }
        surface.playing = studio.playing
    }

    /// Draws on demand while paused. While playing and visible it follows the
    /// display link and reads the audio clock directly, so SwiftUI is not
    /// invalidated per frame. A repeated composition frame is not redrawn.
    final class Surface: MTKView {
        var compositor: MetalCompositor? { didSet { if compositor !== oldValue { invalidate() } } }
        var generation = 0 { didSet { if generation != oldValue { invalidate() } } }
        var intensity = 1.0 { didSet { if intensity != oldValue { invalidate() } } }
        /// The chosen part of the window's pixels, or 0 to follow the computer.
        var detail = 0.0 { didSet { if detail != oldValue { (pace, slow, eased) = (0, 0, 1); invalidate() } } }
        /// What *Automatic* has come to while playing: how long a frame takes, for how many it was too long, and the part it draws now.
        private var pace = 0.0, slow = 0, eased = 1.0
        var parkedTime: Int64 = 0 { didSet { if !playing && parkedTime != oldValue { invalidate() } } }
        var suspended = false { didSet { if suspended != oldValue { updateRunning(); invalidate() } } }
        var playing = false { didSet { if playing != oldValue { if !playing { (pace, slow, eased) = (0, 0, 1) }; updateRunning(); invalidate() } } }
        weak var player: AVPlayer?
        var report: ((String) -> Void)?

        private var lastFrame: Int64?
        private var lastTarget = CGSize.zero
        private var stale = true
        private var visible = true
        private var occlusion: NSObjectProtocol?
        private lazy var metrics = PreviewMetrics(path: ProcessInfo.processInfo.environment["PROTOKE_PREVIEW_METRICS_FILE"])

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
            occlusion = nil
            guard let window else { return }
            occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                               object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.visible = window.occlusionState.contains(.visible) && !window.isMiniaturized
                    self.updateRunning()
                    if self.visible { self.invalidate() }
                }
            }
            visible = window.occlusionState.contains(.visible)
            preferredFramesPerSecond = window.screen?.maximumFramesPerSecond ?? 60
            updateRunning()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            invalidate()
        }

        private func invalidate() {
            stale = true
            if isPaused { needsDisplay = true }
        }

        private func updateRunning() {
            let run = playing && visible && !suspended
            if isPaused == run {
                isPaused = !run
                enableSetNeedsDisplay = !run
            }
        }

        private func currentTime(_ composition: Composition) -> Int64 {
            let seconds = playing ? (player?.currentTime().seconds ?? 0) : Double(parkedTime) / 1_000_000
            let micro = Int64((seconds.isFinite ? max(0, seconds) : 0) * 1_000_000)
            let frame = composition.frameRate.frame(at: micro)
            return composition.frameRate.time(for: min(composition.frameCount - 1, max(0, frame)))
        }

        /// Halves the picture when half a second of frames has taken longer than there is time for. It stays so until playback stops.
        private func follow(_ seconds: Double, _ rate: Composition.Rate) {
            pace += (seconds - pace) * 0.1
            slow = pace > 0.9 * Double(rate.denominator) / Double(rate.numerator) ? slow + 1 : 0
            if slow > 30, eased > 0.25 { (eased, pace, slow) = (eased / 2, 0, 0) }
        }

        override func draw(_ dirtyRect: CGRect) {
            guard let compositor, bounds.width > 0, bounds.height > 0, !suspended else { return }
            let composition = compositor.composition
            let width = Double(composition.width)
            let height = Double(composition.height)
            let backing = convertToBacking(bounds)
            let part = detail > 0 ? detail : playing ? eased : 1, scale = min(1, backing.width / width, backing.height / height) * part
            let target = CGSize(width: max(2, (width * scale).rounded()), height: max(2, (height * scale).rounded()))
            let time = currentTime(composition)
            if !stale && target == lastTarget && time == lastFrame { return }
            if drawableSize != target { drawableSize = target }
            guard let drawable = currentDrawable else { return }
            let start = ProcessInfo.processInfo.systemUptime
            let gpu = compositor.metrics.gpuSeconds
            do {
                // Presented-handlers only count if attached before the present is queued.
                metrics.observe(drawable)
                try compositor.render(time: time, into: drawable.texture, drawable: drawable, intensity: intensity)
                metrics.record(start: start, gpu: compositor.metrics.gpuSeconds - gpu,
                               target: target, unique: time != lastFrame, playing: playing)
                if playing, detail == 0 { follow(ProcessInfo.processInfo.systemUptime - start, composition.frameRate) }
                lastFrame = time
                lastTarget = target
                stale = false
            } catch { report?(error.localizedDescription) }
        }
    }
}

/// Optional measurement written when PROTOKE_PREVIEW_METRICS_FILE is set.
/// Compositor throughput (CPU encode and GPU time) and displayed pacing
/// (intervals between frames the display actually presented) are separate
/// columns.
@MainActor
final class PreviewMetrics {
    private let path: String?
    private var windowStart = ProcessInfo.processInfo.systemUptime
    private var unique = 0
    private var drawn = 0
    private var drawSeconds = 0.0
    private var gpuSeconds = 0.0
    private var presented: [Double] = []
    private var draws: [Double] = []
    private var playingWindow = false

    init(path: String?) {
        self.path = path
        if let path, !FileManager.default.fileExists(atPath: path) {
            let header = "width,height,seconds,uniqueFrames,drawnFrames,cpuEncodeSeconds,gpuSeconds,playing,presented,meanIntervalMs,p95IntervalMs,maxIntervalMs,residentMiB,drawP95IntervalMs,drawMaxIntervalMs\n"
            FileManager.default.createFile(atPath: path, contents: Data(header.utf8))
        }
    }

    func observe(_ drawable: CAMetalDrawable) {
        guard path != nil else { return }
        drawable.addPresentedHandler { [weak self] shown in
            let time = shown.presentedTime
            guard time > 0 else { return }
            Task { @MainActor in self?.presented.append(time) }
        }
    }

    func record(start: Double, gpu: Double, target: CGSize, unique isUnique: Bool, playing: Bool) {
        guard path != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        draws.append(start)
        drawn += 1
        if isUnique { unique += 1 }
        drawSeconds += now - start
        gpuSeconds += gpu
        playingWindow = playingWindow || playing
        let elapsed = now - windowStart
        guard elapsed >= 2 else { return }
        let times = presented.sorted()
        let drawGaps = zip(draws.dropFirst(), draws).map { ($0 - $1) * 1000 }.sorted()
        let intervals = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
        let mean = intervals.isEmpty ? 0 : intervals.reduce(0, +) / Double(intervals.count)
        let p95 = intervals.isEmpty ? 0 : intervals[min(intervals.count - 1, Int(Double(intervals.count) * 0.95))]
        let row = "\(Int(target.width)),\(Int(target.height))"
            + String(format: ",%.3f,%d,%d,%.4f,%.4f,%d,%d,%.2f,%.2f,%.2f,%.1f,%.2f,%.2f\n", elapsed, unique, drawn, drawSeconds, gpuSeconds,
                     playingWindow ? 1 : 0, times.count, mean, p95, intervals.last ?? 0, Self.residentMiB(),
                     drawGaps.isEmpty ? 0 : drawGaps[min(drawGaps.count - 1, Int(Double(drawGaps.count) * 0.95))], drawGaps.last ?? 0)
        if let path, let file = FileHandle(forWritingAtPath: path) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data(row.utf8))
        }
        windowStart = now
        unique = 0; drawn = 0; drawSeconds = 0; gpuSeconds = 0; presented = []; draws = []; playingWindow = false
    }

    static func residentMiB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }
}
