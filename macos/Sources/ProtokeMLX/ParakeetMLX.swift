import Foundation
import MLX
import ProtokeRecognition

/// Parakeet TDT on MLX: the model files and greedy decoding `parakeet_mlx`
/// 0.8.1 uses (Apache-2.0, https://github.com/senstella/parakeet-mlx).
public final class ParakeetMLX {
    public static let files = ["config.json", "model.safetensors"]
    /// The MLX Swift release this is built with; the words were compared on it.
    public static let runtimeVersion = "mlx-swift 0.32.3"
    static let section = 60.0, overlap = 8.0

    public struct Transcript {
        public var words: [RecognisedWord]
        public var sections: [[HeardToken]]
        public var joined: [HeardToken]
    }

    private let network: ParakeetNetwork, mel: MelFeatures
    private let vocabulary: [String], durations: [Int], limit: Int?
    private let secondsPerStep: Double

    public init(model folder: URL) throws {
        for name in Self.files where !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            throw MLXModelError("The speech model is incomplete: \(name) is missing.")
        }
        let config = try JSONDecoder().decode(ParakeetConfig.self, from: Data(contentsOf: folder.appendingPathComponent("config.json")))
        try config.check()
        // Freed buffers are kept for reuse up to this size; without a limit they reach gigabytes.
        Memory.cacheLimit = 512 << 20
        network = try withError { try ParakeetNetwork(weights: folder.appendingPathComponent("model.safetensors"), config: config) }
        mel = MelFeatures(bins: config.preprocessor.features)
        vocabulary = config.joint.vocabulary.map(SectionTokens.text)
        durations = config.decoding.durations
        limit = config.decoding.greedy?.max_symbols
        secondsPerStep = Double(config.encoder.subsampling_factor) / Double(MelFeatures.sampleRate) * Double(MelFeatures.hop)
    }

    /// Words for a whole song of mono samples at 16 kHz.
    public func transcribe(_ samples: [Float], progress: (Double, String) -> Void = { _, _ in }) throws -> Transcript {
        let rate = Double(MelFeatures.sampleRate)
        let ranges = SectionTokens.ranges(count: samples.count, length: Int(Self.section * rate), overlap: Int(Self.overlap * rate), minimum: MelFeatures.hop)
        var sections = [[HeardToken]](), joined = [HeardToken]()
        for (index, range) in ranges.enumerated() {
            progress(0.15 + 0.75 * Double(index) / Double(ranges.count), "Transcribing part \(index + 1) of \(ranges.count)")
            let heard = try withError { try hear(samples[range]) }.map { $0.moved(by: Double(range.lowerBound) / rate) }
            sections.append(heard)
            joined = SectionTokens.join(joined, heard, overlap: Self.overlap)
        }
        return Transcript(words: SectionTokens.words(joined), sections: sections, joined: joined)
    }

    func features(_ samples: ArraySlice<Float>) -> MLXArray? { mel.features(samples) }
    func encode(_ features: MLXArray) -> MLXArray { network.encode(features) }

    /// Greedy TDT decoding of one section.
    private func hear(_ samples: ArraySlice<Float>) throws -> [HeardToken] {
        guard let features = mel.features(samples) else { return [] }
        let encoded = network.encode(features)
        encoded.eval()
        let steps = encoded.dim(1), blank = vocabulary.count
        var tokens = [HeardToken](), step = 0, still = 0
        var (predicted, next) = network.predict(nil, nil)
        while step < steps {
            let scores = network.score(encoded[0..., step..<(step + 1)], predicted).reshaped(-1)
            let token = argMax(scores[...blank]), length = argMax(scores[(blank + 1)...])
            eval(token, length)
            let heard = token.item(Int.self), advance = durations[length.item(Int.self)]
            if heard != blank {
                tokens.append(HeardToken(id: heard, text: vocabulary[heard], start: Double(step) * secondsPerStep, duration: Double(advance) * secondsPerStep))
                (predicted, next) = network.predict(heard, next)
            }
            step += advance
            if advance != 0 {
                still = 0
            } else {
                still += 1
                if let limit, still >= limit {
                    step += 1
                    still = 0
                }
            }
        }
        return tokens
    }
}

extension ParakeetMLX {
    /// Why MLX cannot run here, or nil: it needs Apple silicon's GPU and its
    /// compiled shaders (`mlx-swift_Cmlx.bundle`, see `mlx-library.sh`).
    public static func problem() -> String? {
        #if arch(arm64)
        do {
            try withError { (MLXArray([Float(1), 2]) + Float(1)).eval() }
            return nil
        } catch {
            return "MLX could not start: \(error.localizedDescription)"
        }
        #else
        return "MLX needs Apple silicon."
        #endif
    }
}
