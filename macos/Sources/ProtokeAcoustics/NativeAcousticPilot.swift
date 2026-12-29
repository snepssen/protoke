import AVFoundation
import CryptoKit
import Foundation

/// A disabled-by-default analysis path. A proposal from this API is never a
/// timing edit. The original source and published word clock remain separate.
public enum NativeAcousticPilot {
    public static let version = "protoke.e23.native-spectral/1"

    public enum Failure: LocalizedError {
        case duration, clock, model, diagnostic, pronunciation
        public var errorDescription: String? {
            switch self {
            case .duration: "Pilot analysis accepts nonempty tracks up to 15 minutes. Ordinary timing is still available."
            case .clock: "The stem or sample rate does not match the pilot source clock."
            case .model: "The local acoustic weight bundle is invalid."
            case .pronunciation: "The local pronunciation service failed."
            case .diagnostic: "Full numeric diagnostics are limited to 15 seconds."
            }
        }
    }

    public struct Event: Codable, Equatable, Sendable {
        public let id: String
        public let sample: Int64
        public let role: String
        public let score: Float
    }

    public struct Trace: Codable, Equatable, Sendable {
        public let sample: Int64
        public let pitchHz: Float?
        public let pitchStrength: Float
        public let voiced: Bool
        public let relativeLevelDB: Float
        public let upwardShape: Float
        public let downwardShape: Float
        public let frication: Float?
        public let continuity: Float?
        public let renewal: Float?
    }

    public struct Analysis: Codable, Equatable, Sendable {
        public let schema: String
        public let audioIdentity: String
        public let laneIdentity: String
        public let lane: String
        public let rate: Int
        public let sampleCount: Int64
        public let hop: Int
        public let modelIdentity: String?
        public let events: [Event]
        public let trajectory: [Trace]
    }

    public struct Diagnostic: Codable, Sendable {
        public let sourcePCM: [Float]
        public let pitchPCM16k: [Float]
        public let features: [Float]
        public let shape: [Int]
        public let flux: [Float]
        public let e9: [Float]?
        public let context: [Float]?
        public let e10: [Float]?
        public let power: [[Float]]
    }

    public struct Projection: Encodable, Sendable {
        public let schema = "protoke.e24.native-projection/1"
        public let policy = "E22-strict-additive"
        public let source: String
        public let audioSHA256: String
        public let weightsSHA256: String
        public let spectralWeightsSHA256: String
        public let inputRate: Double
        public let wordInputSHA256: String
        public let masterRate: Int
        public let masterSamples: Int64
        public let occurrenceCount: Int
        /// Present only when a decision file replaced the qualified thresholds.
        public let decisionSHA256: String?
        /// Present only when a syllable file is named. The single sounds stay as they are.
        let syllables: PilotSyllables.Units?
        let words: [PilotProtectedPresentation.Word]
        let diagnostic: PilotPronunciationAnalysis.Diagnostic?
    }

    public struct Result: Sendable {
        public let analysis: Analysis
        public let projection: Projection?
        public let cacheHit: Bool
        public let diagnostic: Diagnostic?
        public let seconds: [String: Double]
    }

    public static func analyse(audio: URL, voice: URL? = nil, lane: String = "lead",
                               weights: URL? = nil, cache: URL? = nil, chunk: Int = 1024,
                               diagnostic: Bool = false,
                               ownership: URL? = nil, wordInput: URL? = nil, espeak: URL? = nil, decision: URL? = nil, syllables: URL? = nil,
                               progress: (String,Double) -> Void = { _,_ in }) throws -> Result {
        let start = ProcessInfo.processInfo.systemUptime
        let mix = try AVAudioFile(forReading: audio)
        let actualRate = mix.processingFormat.sampleRate
        let rate = Int(actualRate.rounded())
        guard actualRate == Double(rate), (16_000...96_000).contains(rate) else { throw Failure.clock }
        let seconds = Double(mix.length) / actualRate
        guard seconds > 0, seconds <= 900 else { throw Failure.duration }
        if diagnostic && seconds > 15 { throw Failure.diagnostic }
        var inputRate = actualRate
        if let voice {
            let stem = try AVAudioFile(forReading: voice)
            inputRate = stem.processingFormat.sampleRate
            let stemSeconds = Double(stem.length) / inputRate
            guard abs(stemSeconds - seconds) <= 0.075 else { throw Failure.clock }
        }
        let window = max(64,min(chunk,16_384))
        progress("Checking audio and cache",0)
        let audioKey = try CoreMLPhonemeModel.fileDigest(audio)
        let voiceKey = try voice.map(CoreMLPhonemeModel.fileDigest) ?? audioKey
        let modelKey = try weights.map(CoreMLPhonemeModel.fileDigest)
        let sourceRole = voice == nil ? "mix" : lane
        let keyText = [version,"reference-odd-mel-grid",audioKey,voiceKey,sourceRole,modelKey ?? "signal-only"].joined(separator:"\n")
        let key = CoreMLPhonemeModel.hex(SHA256.hash(data:Data(keyText.utf8)))
        let entry = cache?.appendingPathComponent(key).appendingPathExtension("json")
        if !diagnostic, ownership == nil, let entry,
           let size = try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 75_000_000,
           let bytes = try? Data(contentsOf:entry),
           let value = try? JSONDecoder().decode(Analysis.self,from:bytes),
           value.schema == version, value.audioIdentity == audioKey, value.laneIdentity == voiceKey,
           value.rate == rate, value.sampleCount == mix.length, value.lane == sourceRole {
            try Task.checkCancellation()
            return Result(analysis:value,projection:nil,cacheHit:true,diagnostic:nil,seconds:["cache":ProcessInfo.processInfo.systemUptime-start])
        }
        var cost = [String:Double]()
        var t = ProcessInfo.processInfo.systemUptime
        let source = try AnalysisAudio.decode(voice ?? audio, rate: rate)
        let available = min(source.count,Int(mix.length))
        guard available > 0 else { throw Failure.clock }
        let pcm = source.count == available ? source : Array(source.prefix(available))
        cost["decode"] = ProcessInfo.processInfo.systemUptime - t
        t = ProcessInfo.processInfo.systemUptime
        let data = try PilotFeatures.measure(pcm, rate:rate, chunk:window) { f in progress("Native acoustic features",0.08 + 0.68*f) }
        cost["features"] = ProcessInfo.processInfo.systemUptime - t
        t = ProcessInfo.processInfo.systemUptime
        progress("Acoustic endpoints",0.77)
        let model = try weights.map(PilotModelBundle.load)
        let scores = try model?.predict(data.features,frames:data.frames,chunk:window)
        cost["models"] = ProcessInfo.processInfo.systemUptime - t
        t = ProcessInfo.processInfo.systemUptime
        let trajectory = stride(from:0,to:data.frames,by:4).map { i in
            let j = i*94
            let hz = data.features[j+91]*500
            return Trace(sample:Int64(i*data.hop),pitchHz:hz>0 ? hz : nil,
                         pitchStrength:data.pitchConfidence[i],voiced:hz>0,relativeLevelDB:data.features[j+30],
                         upwardShape:data.features[j+32],downwardShape:data.features[j+33],
                         frication:scores?.direct[i*5+4],continuity:scores?.continuity[i*6+5],
                         renewal:scores?.direct[i*5+3])
        }
        var events = [Event]()
        for (axis,role) in ["onset","release"].enumerated() {
            if let scores, let model {
                let values = (0..<data.frames).map { scores.direct[5*$0+axis] }
                for i in peaks(values,hop:Double(data.hop)/Double(rate),threshold:model.threshold) {
                    let sample = Int64(i*data.hop)
                    events.append(Event(id:"\(sourceRole)/e9/\(role)/\(sample)",sample:sample,
                                        role:role,score:values[i]))
                }
            } else {
                let values = (0..<data.frames).map { data.flux[2*$0+axis] }
                for i in peaks(values,hop:Double(data.hop)/Double(rate),threshold:5) {
                    let sample = Int64(i*data.hop)
                    events.append(Event(id:"\(sourceRole)/signal/\(role)/\(sample)",sample:sample,
                                        role:role,score:values[i]))
                }
            }
        }
        events.sort { ($0.sample,$0.role) < ($1.sample,$1.role) }
        let value = Analysis(schema:version,audioIdentity:audioKey,laneIdentity:voiceKey,lane:sourceRole,rate:rate,
                             sampleCount:mix.length,hop:data.hop,modelIdentity:model?.identity,
                             events:events,trajectory:trajectory)
        cost["events"] = ProcessInfo.processInfo.systemUptime-t
        try Task.checkCancellation()
        if !diagnostic, ownership == nil, let cache, let entry {
            try FileManager.default.createDirectory(at:cache,withIntermediateDirectories:true)
            try JSONEncoder().encode(value).write(to:entry,options:.atomic)
        }
        var projection: Projection?
        if ownership != nil || wordInput != nil || espeak != nil {
            guard let ownership, let wordInput, let espeak, let scores, let modelKey else { throw Failure.model }
            let tick = ProcessInfo.processInfo.systemUptime
            let model = try PilotOwnershipModels.load(ownership)
            guard let size = try wordInput.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  size <= 2_000_000 else { throw Failure.clock }
            let dataIn = try Data(contentsOf:wordInput)
            let priors = try JSONDecoder().decode([PilotTimedWord].self,from:dataIn)
            let words = priors.compactMap { $0.samples(rate:rate,length:mix.length) }
            let input = PilotOccurrenceFeatures(x:data.features,p:scores.direct,z:scores.continuity,context:scores.context,
                                                rate:rate,hop:data.hop,sampleCount:Int(mix.length))
            progress("Independent acoustic occurrences",0.84)
            let settings = try decision.map(PilotDecision.load) ?? .qualified
            let occurrences = try PilotOccurrences.analyse(input,model:model,chunk:window,decision:settings)
            let units = try syllables.map { file in
                try PilotSyllables.load(file,ownership:CoreMLPhonemeModel.fileDigest(ownership))
                    .units(occurrences,model:model,chunk:window,identity:CoreMLPhonemeModel.fileDigest(file))
            }
            var lattice = PilotPronunciationLattice(espeak:espeak,reductions:model.reductions)
            progress("Protected pronunciation and display",0.94)
            let routes = try words.map { try lattice.routes($0) }
            let result = try PilotPronunciationAnalysis.run(occurrences,words:words,lattices:routes,preferred:nil,
                                                            rules:model.spelling,diagnostic:diagnostic)
            projection = Projection(source:"fresh-native",audioSHA256:audioKey,
                weightsSHA256:try CoreMLPhonemeModel.fileDigest(ownership),spectralWeightsSHA256:modelKey,inputRate:inputRate,
                wordInputSHA256:CoreMLPhonemeModel.hex(SHA256.hash(data:dataIn)),masterRate:rate,masterSamples:mix.length,
                occurrenceCount:occurrences.observations.count,decisionSHA256:try decision.map(CoreMLPhonemeModel.fileDigest),syllables:units,
                words:result.words,diagnostic:result.diagnostic)
            cost["ownershipAndPronunciation"] = ProcessInfo.processInfo.systemUptime-tick
        }
        cost["total"] = ProcessInfo.processInfo.systemUptime-start
        let comparison = diagnostic ? Diagnostic(sourcePCM:pcm,pitchPCM16k:PilotPitch.resample(pcm,rate:rate),
            features:data.features,shape:[data.frames,94],flux:data.flux,e9:scores?.direct,context:scores?.context,
            e10:scores?.continuity,power:PilotFeatures.windows.flatMap { ms in
                [0,min(2*data.hop,pcm.count-1),pcm.count-1].map {
                    PilotFeatures.powerVector(pcm,rate:rate,milliseconds:ms,centre:$0)
                }
            }) : nil
        progress("Acoustic evidence available",1)
        return Result(analysis:value,projection:projection,cacheHit:false,diagnostic:comparison,seconds:cost)
    }

    /// Comparison entry point for the research harness. Never exposes a fresh-audio identity.
    public static func replayOwnership(input: URL, weights: URL, espeak: URL?, chunk: Int) throws -> Projection {
        let payload = try Data(contentsOf:input)
        let r = try JSONDecoder().decode(PilotPronunciationAnalysis.Replay.self,from:payload)
        let frames = r.x.count/94
        guard frames > 0, (16_000...96_000).contains(r.rate), r.hop > 0, r.sampleCount > 0,
              r.x.count == frames*94, r.context.count == frames*66, r.p.count == frames*5, r.z.count == frames*6
        else { throw Failure.clock }
        let model = try PilotOwnershipModels.load(weights)
        let f = PilotOccurrenceFeatures(x:r.x,p:r.p,z:r.z,context:r.context,rate:r.rate,hop:r.hop,sampleCount:r.sampleCount)
        let evidence: PilotOccurrences
        if let archived = r.archived {
            guard archived.coherence.count == frames*5, archived.restart.count == frames,
                  archived.curves.count == frames, archived.curves.allSatisfy({ $0.count == 2 }),
                  archived.observations.enumerated().allSatisfy({
                    $0.offset+1 == $0.element.id && $0.element.family.count == 5 && $0.element.temporal.count == 5
                  }) else { throw Failure.clock }
            evidence = PilotOccurrences(f:f,coherence:archived.coherence,state:[],restart:archived.restart,
                curves:archived.curves,observations:archived.observations,openStarts:[],openReleases:[],restartSamples:[])
        } else {
            evidence = try PilotOccurrences.analyse(f,model:model,chunk:max(64,min(chunk,16_384)))
        }
        let routes: [[PilotPronunciation]]
        if let lattices = r.lattices {
            routes = lattices
        } else {
            guard let espeak else { throw Failure.pronunciation }
            var lattice = PilotPronunciationLattice(espeak:espeak,reductions:model.reductions)
            routes = try r.words.map { try lattice.routes($0) }
        }
        let result = try PilotPronunciationAnalysis.run(evidence,words:r.words,lattices:routes,preferred:r.preferred,
                                                       rules:model.spelling,diagnostic:true,allowClipped:r.archived != nil)
        return Projection(source:"fixture-replay",audioSHA256:"",weightsSHA256:try CoreMLPhonemeModel.fileDigest(weights),
            spectralWeightsSHA256:"",inputRate:Double(r.rate),wordInputSHA256:"",masterRate:r.rate,masterSamples:Int64(r.sampleCount),occurrenceCount:evidence.observations.count,decisionSHA256:nil,syllables:nil,
            words:result.words,diagnostic:result.diagnostic)
    }

    static func peaks(_ v: [Float], hop: Double, threshold: Float) -> [Int] {
        guard v.count >= 3 else { return [] }
        let sigma = 0.004 / hop
        let radius = Int(4*sigma+0.5)
        let weights = (-radius...radius).map { exp(-0.5 * pow(Double($0)/sigma,2)) }
        let scale = weights.reduce(0,+)
        let period = 2*v.count
        let smooth = v.indices.map { i -> Float in
            var value = 0.0
            for (j,w) in weights.enumerated() {
                let u = ((i+j-radius) % period + period) % period
                value += Double(v[u < v.count ? u : period-1-u]) * w
            }
            return Float(value/scale)
        }
        return peaks(smooth, threshold: threshold, separation: 0.028/hop)
    }

    static func peaks<T: FloatingPoint>(_ values: [T], threshold: T, separation: Double) -> [Int] {
        guard values.count >= 3 else { return [] }
        var i = 1, possible = [Int]()
        while i < values.count-1 {
            if values[i-1] < values[i] {
                var j = i
                while j+1 < values.count && values[j+1] == values[i] { j += 1 }
                if j+1 < values.count && values[j+1] < values[i] && values[i] >= threshold {
                    possible.append((i+j)/2)
                }
                i = j+1
            } else { i += 1 }
        }
        let distance = Int(ceil(max(1,separation)))
        var blocked = [Bool](repeating:false,count:values.count), keep = [Int]()
        for i in possible.sorted(by:{ (values[$0],$0) > (values[$1],$1) }) where !blocked[i] {
            keep.append(i)
            for j in max(0,i-distance+1)...min(blocked.count-1,i+distance-1) { blocked[j] = true }
        }
        return keep.sorted()
    }
}
