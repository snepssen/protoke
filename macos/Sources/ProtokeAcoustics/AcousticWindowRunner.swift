#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import ProtokePhonetics

/// Audio preparation, window timing, posterior normalisation and cache identity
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
        var labels = [String]()
        var labelIndices = [String: Int]()
        let labelGroups = manifest.labels.map { label in
            let normalized = label.precomposedStringWithCanonicalMapping
            if let index = labelIndices[normalized] { return index }
            let index = labels.count
            labelIndices[normalized] = index
            labels.append(normalized)
            return index
        }
        let blank = labelGroups[manifest.blankIndex]
        let cacheFile = cache?.appendingPathComponent(key).appendingPathExtension("json")
        if let cacheFile,
           let data = try? Data(contentsOf: cacheFile),
           let evidence = try? JSONDecoder().decode(AcousticEvidence.self, from: data),
           evidence.model == manifest.model, evidence.labels == labels,
           evidence.sampleRate == manifest.sampleRate, evidence.frameHop == manifest.hop,
           evidence.blankIndex == blank, evidence.firstFrameSample == Int64(manifest.firstBinSample % manifest.hop),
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
        let core = Int64(manifest.windowSamples - 2 * manifest.contextSamples)
        let hop = Int64(manifest.hop)
        let phase = Int64(manifest.firstBinSample % manifest.hop)
        var posteriors = [Float]()
        posteriors.reserveCapacity(Int(cells))
        var expectedBin = phase
        for start in stride(from: Int64(0), to: pcm.sampleCount, by: Int(core)) {
            try Task.checkCancellation()
            let origin = start - Int64(manifest.contextSamples)
            let keepUntil = min(start + core, pcm.sampleCount)
            let scores = try predict(pcm.window(start: origin, count: manifest.windowSamples, normalize: manifest.normalize))
            let classes = manifest.labels.count
            let frames = scores.count / classes
            guard scores.count.isMultiple(of: classes), frames > 0, frames <= manifest.windowSamples / manifest.hop + 1 else {
                throw PhoneticError.invalid("The model output does not match the manifest frame and label counts.")
            }
            var masses = [Float](repeating: 0, count: labels.count)
            for frame in 0..<frames {
                let bin = origin + Int64(manifest.firstBinSample) + Int64(frame) * hop
                if bin < start || bin >= keepUntil { continue }
                guard bin == expectedBin else {
                    throw PhoneticError.invalid("Model window timing left a gap in the posterior stream.")
                }
                let row = scores[(frame * classes)..<((frame + 1) * classes)]
                guard row.allSatisfy(\.isFinite), let largest = row.max() else {
                    throw PhoneticError.invalid("The model produced a non-finite logit.")
                }
                for index in masses.indices { masses[index] = 0 }
                for (index, logit) in row.enumerated() { masses[labelGroups[index]] += exp(logit - largest) }
                let denominator = log(masses.reduce(0, +))
                for mass in masses { posteriors.append(min(0, max(-1000, log(mass) - denominator))) }
                expectedBin += hop
            }
            guard expectedBin >= keepUntil else {
                throw PhoneticError.invalid("Model context is too short to cover its output window.")
            }
            progress(Double(keepUntil) / Double(pcm.sampleCount))
        }
        let evidence = AcousticEvidence(model: manifest.model, sampleRate: manifest.sampleRate,
                                        sampleCount: pcm.sampleCount, firstFrameSample: phase, frameHop: manifest.hop,
                                        labels: labels, blankIndex: blank, logProbabilities: posteriors)
        try evidence.validate()
        try Task.checkCancellation()
        if let cache, let cacheFile {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try JSONEncoder().encode(evidence).write(to: cacheFile, options: .atomic)
        }
        return InferenceResult(evidence: evidence, cacheKey: key, cacheHit: false)
    }

}
