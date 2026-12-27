import Darwin
import Foundation
import ProtokeAcoustics

struct Output: Encodable {
    let analysis: NativeAcousticPilot.Analysis
    let projection: NativeAcousticPilot.Projection?
    let diagnostic: NativeAcousticPilot.Diagnostic?
    let seconds: [String:Double]
    let cacheHit: Bool
    let peakRSSBytes: UInt64
    let startupHighWaterBytes: UInt64
}

do {
    var args = Array(CommandLine.arguments.dropFirst())
    guard args.count >= 2 else {
        FileHandle.standardError.write(Data("Usage: protokepilot AUDIO OUTPUT [--voice WAV] [--lane NAME] [--weights JSON] [--cache DIR] [--chunk N] [--diagnostic] [--ownership JSON --words JSON --espeak PATH [--decision JSON] [--syllables JSON]]\n".utf8))
        exit(2)
    }
    let audio = URL(fileURLWithPath:args.removeFirst())
    let output = URL(fileURLWithPath:args.removeFirst())
    var voice: URL?, weights: URL?, cache: URL?, chunk = 1024, diagnostic = false, lane = "lead"
    var ownership: URL?, words: URL?, espeak: URL?, decision: URL?, syllables: URL?, replay = false
    while !args.isEmpty {
        let flag = args.removeFirst()
        if flag == "--diagnostic" { diagnostic = true; continue }
        if flag == "--ownership-replay" { replay = true; continue }
        guard !args.isEmpty else { exit(2) }
        let value = args.removeFirst()
        switch flag {
        case "--voice": voice = URL(fileURLWithPath:value)
        case "--lane": lane = value
        case "--weights": weights = URL(fileURLWithPath:value)
        case "--cache": cache = URL(fileURLWithPath:value)
        case "--ownership": ownership = URL(fileURLWithPath:value)
        case "--words": words = URL(fileURLWithPath:value)
        case "--decision": decision = URL(fileURLWithPath:value)
        case "--syllables": syllables = URL(fileURLWithPath:value)
        case "--espeak": espeak = URL(fileURLWithPath:value)
        case "--chunk": chunk = Int(value) ?? 1024
        default: exit(2)
        }
    }
    let json = JSONEncoder()
    json.outputFormatting = [.sortedKeys]
    if replay {
        guard let ownership else { exit(2) }
        let result = try NativeAcousticPilot.replayOwnership(input:audio,weights:ownership,espeak:espeak,chunk:chunk)
        try json.encode(result).write(to:output,options:.atomic)
        exit(0)
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF,&usage)
    let startup = UInt64(usage.ru_maxrss)
    let result = try NativeAcousticPilot.analyse(audio: audio,voice:voice,lane:lane,weights:weights,cache:cache,
                                                 chunk:chunk,diagnostic:diagnostic,ownership:ownership,wordInput:words,espeak:espeak,decision:decision,syllables:syllables)
    getrusage(RUSAGE_SELF,&usage)
    try json.encode(Output(analysis:result.analysis,projection:result.projection,diagnostic:result.diagnostic,seconds:result.seconds,
                           cacheHit:result.cacheHit,peakRSSBytes:UInt64(usage.ru_maxrss),
                           startupHighWaterBytes:startup)).write(to:output,options:.atomic)
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
