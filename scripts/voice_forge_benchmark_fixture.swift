import Foundation
import VoiceForgeCore
import VoiceForgeTTS

// Build against a local Voice Forge package. This tool is used only for benchmarking.
struct Reference: Encodable {
    let source: String
    let sampleRate: Int
    let sampleCount: Int
    let words: [Word]
    let phrases: [Phrase]
    let tokens: [Token]

    struct Word: Encodable {
        let start: Int
        let end: Int
    }

    struct Phrase: Encodable {
        let firstWord: Int
        let start: Int
        let end: Int
    }

    struct Token: Encodable {
        let word: Int
        let ipa: String
        let start: Int
        let end: Int
    }
}

enum FixtureError: Error {
    case usage
    case missingBundledVoice
    case incompatibleModelTiming
    case ambiguousWords
}

guard (3...4).contains(CommandLine.arguments.count),
      let paceFactor = Double(CommandLine.arguments.dropFirst(3).first ?? "1"),
      (0.55...1.5).contains(paceFactor) else { throw FixtureError.usage }
let audio = URL(fileURLWithPath: CommandLine.arguments[1])
let labels = URL(fileURLWithPath: CommandLine.arguments[2])
guard !FileManager.default.fileExists(atPath: audio.path),
      !FileManager.default.fileExists(atPath: labels.path) else { throw FixtureError.usage }
guard let voice = VoiceEngine.bundledProfiles().first(where: { $0.name == "snepssen" }) else {
    throw FixtureError.missingBundledVoice
}
let engine = try VoiceEngine(profile: voice)
let rate = Int(engine.sampleRate)
guard engine.directsTiming, rate == 22_050 else { throw FixtureError.incompatibleModelTiming }
let takes: [(String, Double, Double)] = [
    ("Soft winds drift past clear blue water", 1.0, 0.25),
    ("Three small ships slipped through thick fog", 1.0, 1.25),
    ("Pat put the paper cup back by the porch", 0.85, 0.50),
    ("We can keep this quiet if you speak softly", 1.20, 2.20),
    ("The same words came back the same words", 1.0, 0.40),
    ("Phew the first wave passed before the next wave came", 1.0, 1.0),
    ("Zoe chose six fresh peaches for lunch", 0.90, 0.30),
    ("Please press pause and then start the test again", 1.0, 0.55),
]
var output = [Float](repeating: 0, count: rate)
var sources = [String]()
var words = [Reference.Word]()
var phrases = [Reference.Phrase]()
var tokens = [Reference.Token]()
for (text, pace, gap) in takes {
    var settings = SynthesisSettings()
    settings.lengthScale = pace * paceFactor
    settings.noiseScale = 0
    settings.noiseW = 0
    let take = try engine.renderTimed(text, settings: settings)
    guard take.frames.count == take.layout.slots.count, !take.frames.isEmpty,
          take.frames.allSatisfy({ $0.isFinite && $0 >= 0 && $0.rounded() == $0 }),
          let frameCount = Int(exactly: take.frames.reduce(0, +)), frameCount > 0,
          take.samples.count == frameCount * 256 else { throw FixtureError.incompatibleModelTiming }
    let count = text.split(separator: " ").count
    guard take.layout.words == count else { throw FixtureError.ambiguousWords }
    phrases.append(Reference.Phrase(firstWord: words.count, start: output.count, end: output.count + take.samples.count))

    var starts = [Int?](repeating: nil, count: count)
    var ends = starts
    var cursor = output.count
    for (slot, frames) in zip(take.layout.slots, take.frames) {
        let end = cursor + Int(frames) * 256
        if starts.indices.contains(slot.word), (slot.kind == .symbol || slot.kind == .blank),
           slot.symbol != "ˈ", slot.symbol != "ˌ", cursor < end {
            if slot.kind == .symbol {
                tokens.append(.init(word: words.count + slot.word, ipa: slot.symbol, start: cursor, end: end))
            }
            starts[slot.word] = starts[slot.word] ?? cursor
            ends[slot.word] = end
        }
        cursor = end
    }
    for (start, end) in zip(starts, ends) {
        guard let start, let end else { throw FixtureError.ambiguousWords }
        words.append(Reference.Word(start: start, end: end))
    }
    output += take.samples
    output += [Float](repeating: 0, count: Int((gap * Double(rate)).rounded()))
    sources.append(text)
}
try Export.writeWAV(output, rate: Double(rate), depth: .pcm24, to: audio)
let reference = Reference(source: sources.joined(separator: "\n"), sampleRate: rate,
                          sampleCount: output.count, words: words, phrases: phrases, tokens: tokens)
try JSONEncoder().encode(reference).write(to: labels, options: .withoutOverwriting)
