import Foundation
import VoiceForgeCore
import VoiceForgeTTS

// E6g: render separate Voice Forge takes with Piper token timing, for controlled fixtures.
// Usage: e6-takes TAKES.json OUTDIR
// TAKES.json: [{"id": "...", "text": "...", "pace": 1.0}]
// Writes OUTDIR/<id>.wav (mono 24-bit, 22.05 kHz) and OUTDIR/<id>.json with word and token sample ranges
// on the synthesis frame clock (256-sample hop, about 11.6 ms). Token ranges are the synthesis schedule,
// not measured acoustic edges. Research tool only.

struct Take: Decodable { let id: String; let text: String; let pace: Double }
struct Token: Encodable { let word: Int; let ipa: String; let start: Int; let end: Int }
struct Word: Encodable { let text: String; let start: Int; let end: Int }
struct Out: Encodable {
    let id: String; let text: String; let pace: Double; let sampleRate: Int; let sampleCount: Int
    let voice: String; let hopSamples: Int; let words: [Word]; let tokens: [Token]
}
enum Failure: Error { case usage, voice, timing, words(String) }

guard CommandLine.arguments.count == 3 else { throw Failure.usage }
let takes = try JSONDecoder().decode([Take].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let voice = VoiceEngine.bundledProfiles().first(where: { $0.name == "snepssen" }) else { throw Failure.voice }
let engine = try VoiceEngine(profile: voice)
let rate = Int(engine.sampleRate)
guard engine.directsTiming else { throw Failure.timing }
for t in takes {
    var settings = SynthesisSettings()
    settings.lengthScale = t.pace
    settings.noiseScale = 0
    settings.noiseW = 0
    let take = try engine.renderTimed(t.text, settings: settings)
    guard take.frames.count == take.layout.slots.count,
          take.samples.count == Int(take.frames.reduce(0, +)) * 256 else { throw Failure.timing }
    let names = t.text.split(separator: " ").map(String.init)
    guard take.layout.words == names.count else { throw Failure.words(t.text) }
    var starts = [Int?](repeating: nil, count: names.count), ends = starts
    var tokens = [Token](), cursor = 0
    for (slot, frames) in zip(take.layout.slots, take.frames) {
        let end = cursor + Int(frames) * 256
        if starts.indices.contains(slot.word), slot.kind == .symbol || slot.kind == .blank,
           slot.symbol != "ˈ", slot.symbol != "ˌ", cursor < end {
            if slot.kind == .symbol { tokens.append(.init(word: slot.word, ipa: slot.symbol, start: cursor, end: end)) }
            starts[slot.word] = starts[slot.word] ?? cursor
            ends[slot.word] = end
        }
        cursor = end
    }
    var words = [Word]()
    for (i, n) in names.enumerated() {
        guard let s = starts[i], let e = ends[i] else { throw Failure.words(t.text) }
        words.append(.init(text: n, start: s, end: e))
    }
    try Export.writeWAV(take.samples, rate: Double(rate), depth: .pcm24, to: dir.appendingPathComponent("\(t.id).wav"))
    let out = Out(id: t.id, text: t.text, pace: t.pace, sampleRate: rate, sampleCount: take.samples.count,
                  voice: voice.name, hopSamples: 256, words: words, tokens: tokens)
    try JSONEncoder().encode(out).write(to: dir.appendingPathComponent("\(t.id).json"))
    print(t.id, take.samples.count)
}
