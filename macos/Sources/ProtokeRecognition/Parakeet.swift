import Foundation
import ProtokeOnnx

/// NVIDIA's Parakeet TDT on ONNX Runtime: the model files, features and greedy
/// decoding `onnx-asr` uses, so both give the same words.
public final class Parakeet {
    public static let files = ["config.json", "vocab.txt", "encoder-model.onnx", "decoder_joint-model.onnx"]

    public let runtimeVersion: String
    private let runtime: OnnxRuntime, encoder: OnnxSession, joint: OnnxSession
    private let features: NemoFeatures
    private let vocabulary: [String], blank: Int
    private let secondsPerFrame: Double, tokensPerFrame: Int
    private let stateShapes: [[Int]]

    private struct Config: Decodable {
        let model_type: String
        let features_size: Int?, subsampling_factor: Int?, max_tokens_per_step: Int?
    }

    public init(model folder: URL, library: URL) throws {
        for name in Self.files where !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            throw OnnxError("The speech model is incomplete: \(name) is missing.")
        }
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: folder.appendingPathComponent("config.json")))
        guard config.model_type == "nemo-conformer-tdt" else { throw OnnxError("Unsupported speech model type: \(config.model_type).") }
        (vocabulary, blank) = try Self.vocabulary(String(contentsOf: folder.appendingPathComponent("vocab.txt"), encoding: .utf8))
        features = NemoFeatures(bins: config.features_size ?? 80)
        secondsPerFrame = 0.01 * Double(config.subsampling_factor ?? 8)
        tokensPerFrame = config.max_tokens_per_step ?? 10
        runtime = try OnnxRuntime(library: library)
        runtimeVersion = runtime.version
        encoder = try OnnxSession(runtime, model: folder.appendingPathComponent("encoder-model.onnx"))
        let joint = try OnnxSession(runtime, model: folder.appendingPathComponent("decoder_joint-model.onnx"))
        stateShapes = try ["input_states_1", "input_states_2"].map {
            let shape = try joint.inputShape($0)
            guard shape.count == 3, shape[0] > 0, shape[2] > 0 else { throw OnnxError("Unexpected decoder state shape.") }
            return [shape[0], 1, shape[2]]
        }
        self.joint = joint
    }

    static func vocabulary(_ text: String) throws -> ([String], Int) {
        var tokens = [Int: String]()
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, let id = Int(parts[1]) else { throw OnnxError("The model's vocabulary could not be read.") }
            tokens[id] = parts[0].replacingOccurrences(of: "\u{2581}", with: " ")
        }
        let ordered = try (0..<tokens.count).map { id -> String in
            guard let token = tokens[id] else { throw OnnxError("The model's vocabulary has gaps.") }
            return token
        }
        guard let blank = ordered.firstIndex(of: "<blk>") else { throw OnnxError("The model's vocabulary has no blank token.") }
        return (ordered, blank)
    }

    /// Words for a whole song of mono samples at 16 kHz.
    public func transcribe(_ samples: [Float], progress: (Double, String) -> Void = { _, _ in }) throws -> [RecognisedWord] {
        let rate = Double(NemoFeatures.sampleRate), parts = SongParts.ranges(samples)
        var words = [RecognisedWord]()
        for (index, part) in parts.enumerated() {
            progress(0.10 + 0.88 * (Double(part.lowerBound) / rate / (Double(samples.count) / rate)),
                     "Transcribing part \(index + 1) of \(parts.count)")
            let offset = Double(part.lowerBound) / rate
            let (tokens, frames) = try decode(samples[part])
            words += Words.merge(tokens: tokens.map { vocabulary[$0] }, times: frames.map { secondsPerFrame * Double($0) },
                                 end: Double(part.count) / rate)
                .map { RecognisedWord(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
        }
        return words
    }

    /// Greedy TDT decoding: token ids and the encoder frame each was emitted at.
    func decode(_ samples: ArraySlice<Float>) throws -> (tokens: [Int], frames: [Int]) {
        let input = features.features(samples)
        guard input.frames > 1 else { return ([], []) }
        let encoded = try encoder.run([
            ("audio_signal", Tensor(runtime, input.values, shape: [1, features.bins, input.columns])),
            ("length", Tensor(runtime, [Int64(input.frames)], shape: [1])),
        ], outputs: ["outputs", "encoded_lengths"])
        let width = encoded[0].shape[1], columns = encoded[0].shape[2]
        let count = try encoded[1].withElements(Int64.self) { Int($0[0]) }
        guard count <= columns else { throw OnnxError("The encoder returned an impossible length.") }

        var states = try stateShapes.map { try Tensor(runtime, [Float](repeating: 0, count: $0.reduce(1, *)), shape: $0) }
        let one = try Tensor(runtime, [Int32(1)], shape: [1])
        var tokens = [Int](), frames = [Int](), time = 0, emitted = 0
        var frame = [Float](repeating: 0, count: width)
        while time < count {
            try encoded[0].withElements(Float.self) { all in for i in 0..<width { frame[i] = all[i * columns + time] } }
            let answer = try joint.run([
                ("encoder_outputs", Tensor(runtime, frame, shape: [1, width, 1])),
                ("targets", Tensor(runtime, [Int32(tokens.last ?? blank)], shape: [1, 1])),
                ("target_length", one), ("input_states_1", states[0]), ("input_states_2", states[1]),
            ], outputs: ["outputs", "output_states_1", "output_states_2"])
            let (token, step) = try answer[0].withElements(Float.self) { scores -> (Int, Int) in
                guard scores.count > vocabulary.count else { throw OnnxError("The decoder returned too few scores.") }
                return (Self.largest(scores[..<vocabulary.count]), Self.largest(scores[vocabulary.count...]))
            }
            if token != blank {
                states = [answer[1], answer[2]]
                tokens.append(token)
                frames.append(time)
                emitted += 1
            }
            if step > 0 {
                time += step
                emitted = 0
            } else if token == blank || emitted == tokensPerFrame {
                time += 1
                emitted = 0
            }
        }
        return (tokens, frames)
    }

    /// NumPy's argmax: the first of equal values, counted from the slice's start.
    private static func largest(_ values: Slice<UnsafeBufferPointer<Float>>) -> Int {
        var best = values.startIndex
        for i in values.indices where values[i] > values[best] { best = i }
        return best - values.startIndex
    }
}
