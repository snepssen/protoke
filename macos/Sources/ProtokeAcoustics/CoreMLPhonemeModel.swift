#if canImport(CoreML)
import CoreML
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import ProtokePhonetics

public struct CoreMLPhonemeManifest: Codable, Sendable {
    public let version: Int
    public let model: AcousticModelIdentity
    public let modelSHA256: String
    public let input: String
    public let output: String
    public let sampleRate: Int
    public let windowSamples: Int
    public let contextSamples: Int
    public let firstBinSample: Int
    public let hop: Int
    public let normalize: Bool
    public let labels: [String]
    public let blankIndex: Int

    public static func read(from url: URL) throws -> Self {
        let manifest = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard manifest.version == 1, manifest.model.tokenKind == .phoneme,
              (8000...48000).contains(manifest.sampleRate), (1...manifest.sampleRate).contains(manifest.hop),
              (1...manifest.sampleRate * 60).contains(manifest.windowSamples),
              (0...manifest.windowSamples / 2).contains(manifest.contextSamples),
              manifest.windowSamples > 2 * manifest.contextSamples,
              manifest.windowSamples.isMultiple(of: manifest.hop),
              manifest.contextSamples.isMultiple(of: manifest.hop),
              (0...manifest.contextSamples).contains(manifest.firstBinSample),
              (2...4096).contains(manifest.labels.count), manifest.labels.indices.contains(manifest.blankIndex),
              Set(manifest.labels.map { Data($0.utf8) }).count == manifest.labels.count,
              manifest.labels.allSatisfy({ !$0.isEmpty }), !manifest.model.id.isEmpty,
              !manifest.model.revision.isEmpty, !manifest.model.license.isEmpty,
              !manifest.input.isEmpty, !manifest.output.isEmpty,
              manifest.modelSHA256.utf8.count == 64,
              manifest.modelSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw PhoneticError.invalid("The Core ML manifest has an invalid phoneme vocabulary, checksum or window configuration.")
        }
        return manifest
    }
}

public struct CoreMLPhonemeModel: AcousticInference {
    public enum Compute: String, Sendable { case cpu, all }
    private let modelURL: URL
    private let manifest: CoreMLPhonemeManifest
    private let compute: Compute
    private let cache: URL?

    public init(model: URL, manifest: CoreMLPhonemeManifest, compute: Compute = .cpu, cache: URL? = nil) {
        modelURL = model
        self.manifest = manifest
        self.compute = compute
        self.cache = cache
    }

    public func infer(_ input: AcousticInput, progress: @Sendable @escaping (Double) -> Void) async throws -> InferenceResult {
        let task = Task.detached(priority: .utility) { try run(input, progress: progress) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func run(_ audio: AcousticInput, progress: (Double) -> Void) throws -> InferenceResult {
        #if canImport(CoreML)
        try AcousticWindowRunner(modelURL: modelURL, manifest: manifest, backend: compute.rawValue, cache: cache)
            .run(audio, progress: progress) {
                let compiled = modelURL.pathExtension == "mlmodelc" ? modelURL : try MLModel.compileModel(at: modelURL)
                defer { if compiled != modelURL { try? FileManager.default.removeItem(at: compiled) } }
                let configuration = MLModelConfiguration()
                configuration.computeUnits = compute == .cpu ? .cpuOnly : .all
                let model = try MLModel(contentsOf: compiled, configuration: configuration)
                let shape = model.modelDescription.inputDescriptionsByName[manifest.input]?.multiArrayConstraint?.shape
                guard let shape, [ [manifest.windowSamples], [1, manifest.windowSamples] ].contains(shape.map(\.intValue)) else {
                    throw PhoneticError.invalid("The Core ML input must accept one fixed-length mono PCM window.")
                }
                let tensor = try MLMultiArray(shape: shape, dataType: .float32)
                let features = try MLDictionaryFeatureProvider(dictionary: [manifest.input: MLFeatureValue(multiArray: tensor)])
                return { pcm in
                    tensor.withUnsafeMutableBufferPointer(ofType: Float.self) { target, strides in
                        let step = strides.last ?? 1
                        for index in pcm.indices { target[index * step] = pcm[index] }
                    }
                    guard let output = try model.prediction(from: features).featureValue(for: manifest.output)?.multiArrayValue else {
                        throw PhoneticError.invalid("The Core ML output must expose frame logits as a multiarray.")
                    }
                    let shape = output.shape.map(\.intValue)
                    let labels = manifest.labels.count
                    guard shape.count == 2 || (shape.count == 3 && shape[0] == 1),
                          let frames = shape.dropLast().last, shape.last == labels,
                          frames > 0, frames <= manifest.windowSamples / manifest.hop + 1 else {
                        throw PhoneticError.invalid("The Core ML output must have shape [frames, labels] or [1, frames, labels].")
                    }
                    let strides = output.strides.map(\.intValue)
                    let frameStride = strides[strides.count - 2], labelStride = strides[strides.count - 1]
                    func flatten<T: BinaryFloatingPoint>(_ logits: UnsafeBufferPointer<T>) -> [Float] {
                        if frameStride == labels && labelStride == 1 {
                            return logits.prefix(frames * labels).map { Float($0) }
                        }
                        var result = [Float]()
                        result.reserveCapacity(frames * labels)
                        for frame in 0..<frames {
                            for label in 0..<labels { result.append(Float(logits[frame * frameStride + label * labelStride])) }
                        }
                        return result
                    }
                    switch output.dataType {
                    case .float32: return output.withUnsafeBufferPointer(ofType: Float.self, flatten)
                    case .float16: return output.withUnsafeBytes { bytes in
                        let logits = bytes.bindMemory(to: UInt16.self).map(HalfFloat.value)
                        return logits.withUnsafeBufferPointer(flatten)
                    }
                    case .double: return output.withUnsafeBufferPointer(ofType: Double.self, flatten)
                    default: throw PhoneticError.invalid("The model output must contain floating-point logits.")
                    }
                }
            }
        #else
        throw PhoneticError.invalid("Core ML models run on a Mac only. Use the ONNX model with --onnx-vocab.")
        #endif
    }

    /// The package digest hashes sorted records of relative path, NUL, hex digest and newline.
    public static func modelDigest(_ url: URL) throws -> String {
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        let resource = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if resource.isRegularFile == true { return try fileDigest(url) }
        guard resource.isDirectory == true else { throw PhoneticError.invalid("Choose a local Core ML model.") }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var files = [URL]()
        func scan(_ folder: URL) throws {
            for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                let values = try item.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { throw PhoneticError.invalid("Model packages must be self-contained.") }
                if values.isDirectory == true { try scan(item) }
                if values.isRegularFile == true { files.append(item) }
            }
        }
        try scan(url)
        guard !files.isEmpty else { throw PhoneticError.invalid("The model directory is empty.") }
        var digest = SHA256()
        for file in files.sorted(by: { $0.path < $1.path }) {
            let path = file.path.dropFirst(url.path.count + 1)
            digest.update(data: Data("\(path)\u{0}\(try fileDigest(file))\n".utf8))
        }
        return hex(digest.finalize())
    }

    static func fileDigest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return hex(digest.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        #if canImport(CryptoKit)
        digest.map { String(format: "%02x", $0) }.joined()
        #else
        digest
        #endif
    }
}
