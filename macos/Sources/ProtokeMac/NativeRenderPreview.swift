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

@MainActor
final class RenderProof {
    let compositor: MetalCompositor
    let player: AVPlayer
    let position: Double
    private static var testFailure = ProcessInfo.processInfo.environment["PROTOKE_TEST_PREVIEW_FAILURE"] == "1"

    init?(_ recipe: NativePreviewRecipe) throws {
        guard let composition = recipe.composition, let audio = recipe.audio else { return nil }
        if Self.testFailure {
            Self.testFailure = false
            throw RenderFailure.unavailable("Injected preview initialisation failure.")
        }
        let url = URL(fileURLWithPath: audio)
        compositor = try MetalCompositor(composition: composition, baseURL: url.deletingLastPathComponent())
        player = AVPlayer(url: url)
        position = recipe.position ?? 0
    }
}

struct DirectorResponse: Decodable {
    let settings: StudioSettings
    let plan: String?
}

struct AutomationResponse: Decodable {
    let patch: Composition.AutomationPatch?
}

struct NativeRenderPreview: View {
    @Bindable var studio: StudioModel
    let proof: RenderProof
    @State private var cursor = 0.0
    @State private var clock: Any?
    @State private var playing = false
    @State private var editing = false
    @State private var speed: Float = 1
    @State private var showAutomation = false
    @State private var resolution = 1.0 / 2
    @State private var issue: String?
    private var duration: Double { Double(proof.compositor.composition.duration) / 1_000_000 }
    private var frameTime: Int64 {
        let composition = proof.compositor.composition
        let frame = composition.frameRate.frame(at: Int64(cursor * 1_000_000))
        return composition.frameRate.time(for: min(composition.frameCount - 1, frame))
    }

    var body: some View {
        VStack(spacing: 10) {
            MetalSurface(compositor: proof.compositor, time: frameTime, resolution: resolution,
                         intensity: studio.intensity, revision: studio.automationRevision, issue: $issue)
                .aspectRatio(Double(proof.compositor.composition.width) / Double(proof.compositor.composition.height),
                             contentMode: .fit)
                .background(.black)
                .accessibilityLabel("Rendered composition")
                .accessibilityValue(proof.compositor.composition.activeCue(at: frameTime)?.activeText ?? "")
            if proof.compositor.composition.automationIntensity != nil {
                HStack {
                    AmountSlider(label: "Intensity", value: $studio.intensity, range: 0...1.5, percent: true)
                    Spacer()
                    Button("Edit Modulation…") { showAutomation = true }
                }
            }
            if let issue {
                Text(issue).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                Button("Retry Live Preview") { Task { await studio.preview() } }
            }
            HStack {
                Button {
                    if playing { proof.player.pause() } else { proof.player.rate = speed }
                    playing.toggle()
                } label: { Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") }
                Slider(value: $cursor, in: 0...max(0.001, duration), onEditingChanged: { active in
                    editing = active
                    if !active {
                        proof.player.seek(to: CMTime(seconds: cursor, preferredTimescale: 1_000_000),
                                          toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }).accessibilityLabel("Composition position")
                Text(cursor, format: .number.precision(.fractionLength(2))).monospacedDigit()
                Picker("Speed", selection: $speed) {
                    Text("0.5×").tag(Float(0.5))
                    Text("1×").tag(Float(1))
                }.fixedSize()
                Picker("Preview size", selection: $resolution) {
                    Text("Half").tag(0.5)
                    Text("Full").tag(1.0)
                }.fixedSize()
            }
        }
        .popover(isPresented: $showAutomation, arrowEdge: .trailing) {
            AutomationEditor(studio: studio, position: cursor)
        }
        .onChange(of: issue) { _, value in
            if value != nil { Task { await studio.recordPreviewFailure() } }
        }
        .onChange(of: speed) { _, value in if playing { proof.player.rate = value } }
        .onAppear {
            cursor = proof.position
            proof.player.seek(to: CMTime(seconds: cursor, preferredTimescale: 1_000_000),
                              toleranceBefore: .zero, toleranceAfter: .zero)
            clock = proof.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { time in
                MainActor.assumeIsolated {
                    if !editing {
                        let seconds = time.seconds
                        if seconds.isFinite { cursor = min(max(seconds, 0), duration) }
                        if cursor >= duration { playing = false }
                    }
                }
            }
        }
        .onDisappear {
            proof.player.pause()
            if let clock { proof.player.removeTimeObserver(clock); self.clock = nil }
        }
    }
}

private struct MetalSurface: NSViewRepresentable {
    let compositor: MetalCompositor
    let time: Int64
    let resolution: Double
    let intensity: Double
    let revision: Int
    @Binding var issue: String?

    func makeNSView(context: Context) -> Surface {
        let surface = Surface(frame: .zero, device: compositor.device)
        surface.framebufferOnly = true
        surface.colorPixelFormat = .bgra8Unorm
        surface.isPaused = true
        surface.enableSetNeedsDisplay = true
        surface.autoResizeDrawable = false
        surface.compositor = compositor
        return surface
    }

    func updateNSView(_ surface: Surface, context: Context) {
        surface.time = time
        surface.intensity = intensity
        surface.revision = revision
        surface.drawableSize = CGSize(width: Double(compositor.composition.width) * resolution,
                                      height: Double(compositor.composition.height) * resolution)
        surface.report = { message in
            Task { @MainActor in issue = message }
        }
        surface.needsDisplay = true
    }

    final class Surface: MTKView {
        var compositor: MetalCompositor?
        var time: Int64 = 0
        var intensity = 1.0
        var revision = 0
        var report: ((String) -> Void)?

        override func draw(_ dirtyRect: CGRect) {
            guard let compositor, let drawable = currentDrawable else { return }
            do { try compositor.render(time: time, into: drawable.texture, drawable: drawable, intensity: intensity) }
            catch { report?(error.localizedDescription) }
        }
    }
}
