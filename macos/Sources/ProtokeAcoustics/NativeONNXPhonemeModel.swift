import Foundation
import ProtokePhonetics
#if canImport(OnnxRuntimeBindings)
import OnnxRuntimeBindings
#endif

/// Local CPU inference for the pinned IPA experiment. It is built only when
/// the workspace explicitly supplies the ONNX Runtime Swift package.
public struct NativeONNXPhonemeModel: AcousticInference {
    public enum Graph: String, Sendable { case optimized, reference }
    public static let modelSHA256 = "3d1479b5c70836645a4310902479f7f7e8bbc8c16c58745d918804f4f6f9d120"
    public static let vocabularySHA256 = "d732ab2456c0c017930001dc9af0b41b3b93d25b2eb9740bf9d925508d7d87d0"
    public static let revision = "0c57084ff1713c6ab2edd62ff710176c705f2a27"

    public static var isAvailable: Bool {
        #if canImport(OnnxRuntimeBindings)
        true
        #else
        false
        #endif
    }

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
        #if canImport(OnnxRuntimeBindings)
        let task = Task.detached(priority: .utility) { try run(input, progress: progress) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        #else
        throw PhoneticError.invalid("This build has no native ONNX Runtime backend.")
        #endif
    }

    #if canImport(OnnxRuntimeBindings)
    private func run(_ audio: AcousticInput, progress: (Double) -> Void) throws -> InferenceResult {
        guard modelURL.pathExtension.lowercased() == "onnx",
              try CoreMLPhonemeModel.fileDigest(vocabulary) == Self.vocabularySHA256 else {
            throw PhoneticError.invalid("Select the pinned IPA ONNX model and its matching vocabulary JSON.")
        }
        // Swift dictionaries collapse canonical equivalents. Extract the pinned
        // JSON object's entries first so both original class indices survive.
        let contents = try String(contentsOf: vocabulary, encoding: .utf8)
        let entries = contents.matches(of: /("(?:[^"\\]|\\.)*")\s*:\s*(\d+)/)
        let ordered = try entries.map { entry in
            (key: try JSONDecoder().decode(String.self, from: Data(entry.1.utf8)), value: Int(entry.2) ?? -1)
        }.sorted { $0.value < $1.value }
        guard ordered.map(\.value) == Array(0..<392), ordered.first?.key == "<pad>" else {
            throw PhoneticError.invalid("The IPA vocabulary labels do not match the model.")
        }
        let manifest = CoreMLPhonemeManifest(version: 1,
            model: AcousticModelIdentity(id: "wav2vec2-lv-60-espeak-cv-ft-int8", revision: Self.revision,
                                         license: "Apache-2.0", tokenKind: .phoneme, languages: []),
            modelSHA256: Self.modelSHA256, input: "input_values", output: "logits", sampleRate: 16_000,
            windowSamples: 256_000, contextSamples: 32_000, firstBinSample: 40, hop: 320,
            normalize: true, labels: ordered.map(\.key), blankIndex: 0)
        let version = ORTVersion() ?? "unknown"
        let backend = graph == .optimized ? "onnx-cpu-\(version)" : "onnx-cpu-\(version)-reference"
        return try AcousticWindowRunner(modelURL: modelURL, manifest: manifest, backend: backend, cache: cache)
            .run(audio, progress: progress) {
                let environment = try ORTEnv(loggingLevel: .warning)
                let options = try ORTSessionOptions()
                try options.setIntraOpNumThreads(4)
                try options.setGraphOptimizationLevel(graph == .reference ? .none : .all)
                let session = try ORTSession(env: environment, modelPath: modelURL.path, sessionOptions: options)
                guard try session.inputNames() == [manifest.input], try session.outputNames().contains(manifest.output) else {
                    throw PhoneticError.invalid("The ONNX input and output names do not match the pinned manifest.")
                }
                return { pcm in
                    let input = pcm.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress, length: $0.count) }
                    let tensor = try ORTValue(tensorData: input, elementType: .float, shape: [1, NSNumber(value: pcm.count)])
                    guard let output = try session.run(withInputs: [manifest.input: tensor],
                        outputNames: [manifest.output], runOptions: nil)[manifest.output] else {
                        throw PhoneticError.invalid("The ONNX acoustic model returned no logits.")
                    }
                    let info = try output.tensorTypeAndShapeInfo()
                    let shape = info.shape.map(\.intValue)
                    guard info.elementType == .float, shape.count == 3, shape[0] == 1,
                          shape[1] > 0, shape[1] <= manifest.windowSamples / manifest.hop + 1,
                          shape[2] == manifest.labels.count else {
                        throw PhoneticError.invalid("The ONNX logits must have shape [1, frames, labels].")
                    }
                    let data = try output.tensorData() as Data
                    guard data.count == shape[1] * shape[2] * MemoryLayout<Float>.size else {
                        throw PhoneticError.invalid("The ONNX logit payload is incomplete.")
                    }
                    // Copy while ORT still owns the tensor.
                    return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                }
            }
    }
    #endif
}
