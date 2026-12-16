import CryptoKit
import Foundation
import ProtokePerformance
#if canImport(OnnxRuntimeBindings)
import OnnxRuntimeBindings
#endif

/// The music-lyrics character CTC model (redbaty/ytm-lyrics-aligner int8 ONNX, MIT, weights from
/// mrfakename/w2v-bert-2.0-music-lyrics-ctc). Frozen research configuration: master mix, 30 s windows,
/// 2 s context each side, centre crop, 20 ms frames. Posteriors are cached as float16 on disk so a
/// changed lyric sheet or creative setting never reruns inference.
public struct MusicLyricsModel: Sendable {
    public static let modelFile = "aligner-int8.onnx"
    public static let modelSHA256 = "5bb8ae0e6ce301e366514c2210912d5454fd4e8433c76084d3932a1f1e481c20"
    public static let vocabularySHA256 = "d5cfe4824d661f406b027e7ffcaa0847de938a0590fb78f148862c1d53309b27"
    public static let revision = "5a75dac46091289a9040ac88fca5cf288ea85699"
    static let hop = 320

    public static var isAvailable: Bool {
        #if canImport(OnnxRuntimeBindings)
        true
        #else
        false
        #endif
    }

    public struct Report: Codable, Sendable {
        public var cacheHit = false
        public var windows = 0
        public var featureSeconds = 0.0
        public var inferenceSeconds = 0.0
        public var loadSeconds = 0.0
    }

    let directory: URL
    let cache: URL?
    /// Frozen quality configuration: 30 s windows, 2 s context. Low-memory mode (E6a): 16 s / 4 s,
    /// about 2 GB peak instead of about 4 GB, at a measured cost of 10 more development word fixes.
    public let window: Double
    public let context: Double

    public static func digest(_ url: URL) throws -> String { try CoreMLPhonemeModel.fileDigest(url) }

    /// Low-memory mode on machines with 8 GB or less, unless the caller decides.
    public static var lowMemoryByDefault: Bool { ProcessInfo.processInfo.physicalMemory <= 8 << 30 }

    public init(directory: URL, cache: URL?, lowMemory: Bool = MusicLyricsModel.lowMemoryByDefault) {
        self.directory = directory
        self.cache = cache
        window = lowMemory ? 16 : 30
        context = lowMemory ? 4 : 2
    }

    public func labels() throws -> (labels: [String?], blank: Int, separator: Int) {
        let url = directory.appendingPathComponent("vocab.json")
        guard try CoreMLPhonemeModel.fileDigest(url) == Self.vocabularySHA256 else {
            throw PerformanceError.model("The music-lyrics vocabulary does not match the pinned revision.")
        }
        // No two keys of this vocabulary are canonically equivalent (checked), so a dictionary is safe.
        guard let table = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Int] else {
            throw PerformanceError.model("The music-lyrics vocabulary is not a JSON object of label indices.")
        }
        var labels = [String?](repeating: nil, count: table.count)
        for (key, index) in table {
            guard labels.indices.contains(index), labels[index] == nil else {
                throw PerformanceError.model("The music-lyrics vocabulary has a duplicate or out-of-range index.")
            }
            labels[index] = key
        }
        guard labels.count == 921, labels[0] == "<blank>", labels[1] == "|" else {
            throw PerformanceError.model("The music-lyrics vocabulary labels do not match the model.")
        }
        return (labels, 0, 1)
    }

    /// Runs (or reuses) inference on 16 kHz mono samples of the master mix.
    public func posteriors(samples: [Float], identity: String, progress: (Double) -> Void) throws -> (CharacterPosteriors, Report) {
        let (labels, blank, separator) = try labels()
        let key = CoreMLPhonemeModel.hex(SHA256.hash(data: Data("music-lyrics/\(Self.revision)/int8/\(window)-\(context)-crop/\(identity)".utf8)))
        let file = cache?.appendingPathComponent(key).appendingPathExtension("f16")
        let frames = samples.count / Self.hop
        var report = Report()
        if let file, let data = try? Data(contentsOf: file), data.count == frames * labels.count * 2 {
            let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)).map(Float.init) }
            report.cacheHit = true
            progress(1)
            return (CharacterPosteriors(logProbs: values, frames: frames, labels: labels, blank: blank, separator: separator,
                                        origin: 0, hop: Double(Self.hop) / 16_000), report)
        }
        #if canImport(OnnxRuntimeBindings)
        let model = directory.appendingPathComponent(Self.modelFile)
        guard try CoreMLPhonemeModel.fileDigest(model) == Self.modelSHA256 else {
            throw PerformanceError.model("The music-lyrics model checksum differs from the pinned int8 file.")
        }
        var logProbs = [Float](repeating: 0, count: frames * labels.count)
        try autoreleasepool {
            let started = Date()
            let environment = try ORTEnv(loggingLevel: .warning)
            let options = try ORTSessionOptions()
            try options.setIntraOpNumThreads(4)
            try options.setGraphOptimizationLevel(.all)
            let session = try ORTSession(env: environment, modelPath: model.path, sessionOptions: options)
            guard try Set(session.inputNames()) == ["features", "attention_mask"], try session.outputNames().contains("log_probs") else {
                throw PerformanceError.model("The music-lyrics ONNX graph has unexpected input or output names.")
            }
            let run = try ORTRunOptions()
            // return activation memory to the system after each window (bounded peak on long songs)
            try run.addConfigEntry(withKey: "memory.enable_memory_arena_shrinkage", value: "cpu:0")
            report.loadSeconds = Date().timeIntervalSince(started)
            let frontend = SeamlessFrontend()
            let rate = SeamlessFrontend.sampleRate
            let centre = Int((window - 2 * context) * Double(rate)), ctx = Int(context * Double(rate))
            var s = 0
            let n = samples.count
            let windows = max(1, Int((Double(n) / Double(centre)).rounded(.up)))
            while true {
                try Task.checkCancellation()
                let a = max(0, s - ctx), b = min(n, s + centre + ctx)
                let k0 = s, k1 = min(n, s + centre)
                let t0 = Date()
                let (features, mask, stacked) = frontend.features(samples[a..<b])
                report.featureSeconds += Date().timeIntervalSince(t0)
                if stacked > 0 {
                    let t1 = Date()
                    try autoreleasepool {
                        let input = features.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress, length: $0.count) }
                        let maskData = mask.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress, length: $0.count) }
                        let featureTensor = try ORTValue(tensorData: input, elementType: .float, shape: [1, NSNumber(value: stacked), 160])
                        let maskTensor = try ORTValue(tensorData: maskData, elementType: .int64, shape: [1, NSNumber(value: stacked)])
                        guard let output = try session.run(withInputs: ["features": featureTensor, "attention_mask": maskTensor],
                                                           outputNames: ["log_probs"], runOptions: run)["log_probs"] else {
                            throw PerformanceError.model("The music-lyrics model returned no posteriors.")
                        }
                        let shape = try output.tensorTypeAndShapeInfo().shape.map(\.intValue)
                        guard shape.count == 3, shape[2] == labels.count else {
                            throw PerformanceError.model("The music-lyrics posteriors have an unexpected shape.")
                        }
                        let data = try output.tensorData() as Data
                        data.withUnsafeBytes { raw in
                            let values = raw.bindMemory(to: Float.self)
                            let fa = a / Self.hop
                            let f0 = (k0 - a) / Self.hop, f1 = min(shape[1], (k1 - a) / Self.hop)
                            guard f1 > f0 else { return }
                            for f in f0..<f1 where fa + f < frames {
                                let src = f * labels.count, dst = (fa + f) * labels.count
                                for k in 0..<labels.count { logProbs[dst + k] = values[src + k] }
                            }
                        }
                    }
                    report.inferenceSeconds += Date().timeIntervalSince(t1)
                }
                report.windows += 1
                progress(min(1, Double(report.windows) / Double(windows)))
                if s + centre >= n { break }
                s += centre
            }
        }
        // the cache stores float16; round every run the same way so cached and fresh results agree
        for i in logProbs.indices { logProbs[i] = Float(Float16(logProbs[i])) }
        if let file {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let half = logProbs.map(Float16.init)
            try half.withUnsafeBytes { try Data($0).write(to: file, options: .atomic) }
        }
        return (CharacterPosteriors(logProbs: logProbs, frames: frames, labels: labels, blank: blank, separator: separator,
                                    origin: 0, hop: Double(Self.hop) / 16_000), report)
        #else
        throw PerformanceError.model("This build has no native ONNX Runtime backend.")
        #endif
    }
}

public enum PerformanceError: LocalizedError {
    case model(String), audio(String)
    public var errorDescription: String? {
        switch self {
        case .model(let message), .audio(let message): message
        }
    }
}
