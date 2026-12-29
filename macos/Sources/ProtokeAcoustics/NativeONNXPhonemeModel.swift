import Foundation
import PhonemeRecognition
import ProtokeOnnx
import ProtokePhonetics

/// acoustic-core's phoneme recogniser on the runtime the app bundles, with checksums and saved answers.
public struct NativeONNXPhonemeModel: AcousticInference {
    public enum Graph: String, Sendable { case optimized, reference }
    public static let modelSHA256 = PhonemeRecogniser.modelSHA256
    public static let vocabularySHA256 = PhonemeRecogniser.vocabularySHA256
    public static let revision = PhonemeRecogniser.revision

    public static var isAvailable: Bool { MusicLyricsModel.isAvailable }

    private let modelURL: URL
    private let vocabulary: URL
    private let cache: URL?
    private let graph: Graph

    public init(model: URL, vocabulary: URL, cache: URL? = nil, graph: Graph = .optimized) {
        modelURL = model
        self.vocabulary = vocabulary
        self.cache = cache
        self.graph = graph
    }

    public func infer(_ input: AcousticInput, progress: @Sendable @escaping (Double) -> Void) async throws -> InferenceResult {
        let task = Task.detached(priority: .utility) { try run(input, progress: progress) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func run(_ audio: AcousticInput, progress: (Double) -> Void) throws -> InferenceResult {
        guard modelURL.pathExtension.lowercased() == "onnx",
              try CoreMLPhonemeModel.fileDigest(vocabulary) == Self.vocabularySHA256 else {
            throw PhoneticError.invalid("Select the pinned IPA ONNX model and its matching vocabulary JSON.")
        }
        let labels = try PhonemeRecogniser.labels(vocabulary), plan = PhonemeRecogniser.plan(labels)
        let manifest = CoreMLPhonemeManifest(version: 1,
            model: AcousticModelIdentity(id: "wav2vec2-lv-60-espeak-cv-ft-int8", revision: Self.revision,
                                         license: "Apache-2.0", tokenKind: .phoneme, languages: []),
            modelSHA256: Self.modelSHA256, input: PhonemeRecogniser.input, output: PhonemeRecogniser.output, sampleRate: plan.sampleRate,
            windowSamples: plan.windowSamples, contextSamples: plan.contextSamples, firstBinSample: plan.firstBinSample, hop: plan.hop,
            normalize: plan.normalize, labels: labels, blankIndex: 0)
        let runtime = try MusicLyricsModel.openRuntime(), version = runtime.version
        let backend = graph == .optimized ? "onnx-cpu-\(version)" : "onnx-cpu-\(version)-reference"
        return try AcousticWindowRunner(modelURL: modelURL, manifest: manifest, backend: backend, cache: cache)
            .run(audio, progress: progress) {
                try PhonemeRecogniser(runtime, model: modelURL, vocabulary: vocabulary, optimised: graph == .optimized).predict
            }
    }
}
