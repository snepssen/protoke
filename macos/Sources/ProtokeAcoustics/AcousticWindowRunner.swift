#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import PhonemeRecognition
import ProtokePhonetics

/// Audio preparation, checksums and cache identity, around acoustic-core's windows. They
/// are shared by the Core ML and optional native ONNX prediction backends.
struct AcousticWindowRunner {
    let modelURL: URL
    let manifest: CoreMLPhonemeManifest
    let backend: String
    let cache: URL?

    func run(_ audio: AcousticInput, progress: (Double) -> Void,
             load: () throws -> ([Float]) throws -> [Float]) throws -> InferenceResult {
        progress(0)
        let modelDigest = try CoreMLPhonemeModel.modelDigest(modelURL)
        guard modelDigest == manifest.modelSHA256 else {
            throw PhoneticError.invalid("The local model checksum differs from its manifest.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var keyData = Data("protoke-acoustics-2/\(backend)/\(audio.stemOffsetSeconds.bitPattern)\n".utf8)
        keyData.append(try encoder.encode(manifest))
        keyData.append(Data(try CoreMLPhonemeModel.fileDigest(audio.audio).utf8))
        if let voice = audio.vocalStem { keyData.append(Data(try CoreMLPhonemeModel.fileDigest(voice).utf8)) }
        let key = CoreMLPhonemeModel.hex(SHA256.hash(data: keyData))
        let plan = WindowPlan(sampleRate: manifest.sampleRate, windowSamples: manifest.windowSamples, contextSamples: manifest.contextSamples, firstBinSample: manifest.firstBinSample,
                              hop: manifest.hop, normalize: manifest.normalize, labels: manifest.labels, blankIndex: manifest.blankIndex)
        let labels = plan.labels, blank = plan.blankIndex
        let cacheFile = cache?.appendingPathComponent(key).appendingPathExtension("json")
        if let cacheFile,
           let data = try? Data(contentsOf: cacheFile),
           let evidence = try? JSONDecoder().decode(AcousticEvidence.self, from: data),
           evidence.model == manifest.model, evidence.labels == labels,
           evidence.sampleRate == manifest.sampleRate, evidence.frameHop == manifest.hop,
           evidence.blankIndex == blank, evidence.firstFrameSample == plan.firstFrameSample,
           (try? evidence.validate()) != nil {
            try Task.checkCancellation()
            progress(1)
            return InferenceResult(evidence: evidence, cacheKey: key, cacheHit: true)
        }

        let pcm = try AnalysisAudio.prepare(audio, rate: manifest.sampleRate)
        let cells = (pcm.sampleCount / Int64(manifest.hop) + 1) * Int64(labels.count)
        guard cells <= 20_000_000 else {
            throw PhoneticError.invalid("Posterior storage exceeds the native experiment's memory budget. Use a shorter excerpt.")
        }
        let predict = try load()
        let heard = try plan.posteriors(pcm.recording, progress: progress, predict: predict)
        let evidence = AcousticEvidence(model: manifest.model, sampleRate: manifest.sampleRate,
                                        sampleCount: pcm.sampleCount, firstFrameSample: heard.firstFrameSample, frameHop: heard.frameHop,
                                        labels: labels, blankIndex: blank, logProbabilities: heard.logProbabilities)
        try evidence.validate()
        try Task.checkCancellation()
        if let cache, let cacheFile {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try JSONEncoder().encode(evidence).write(to: cacheFile, options: .atomic)
        }
        return InferenceResult(evidence: evidence, cacheKey: key, cacheHit: false)
    }

}
