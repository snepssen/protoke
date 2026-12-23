import Foundation
import Testing
@testable import ProtokeVoice
import ProtokeNumerics

struct VoiceTests {
    /// A 200 Hz tone that opens and closes `syllables` times a second, at the voice band's 4 kHz.
    static func tone(_ seconds: Double, syllables: Double) -> [Float] {
        (0..<Int(seconds * 4000)).map { i in
            let t = Double(i) / 4000
            return Float(0.4 * sin(2 * .pi * 200 * t) * (syllables == 0 ? 1 : 0.5 + 0.5 * sin(2 * .pi * syllables * t)))
        }
    }

    @Test func aSteadyPadIsNotAVoiceButAHeldNoteInAStemIs() {
        let pad = VoiceMeasure(samples: Self.tone(6, syllables: 0), isolated: false)
        #expect(pad.levels.count == 300)
        #expect(pad.strengths.allSatisfy { $0 < 0.12 })
        #expect(VoiceMeasure(samples: Self.tone(6, syllables: 0), isolated: true).strengths.allSatisfy { $0 > 0.9 })
        #expect(VoiceMeasure(samples: Self.tone(6, syllables: 5), isolated: false).strengths[100..<200].contains { $0 > 0.5 })
    }

    @Test func silenceAndTinyFilesAreSafe() {
        let silent = VoiceMeasure(samples: [Float](repeating: 0, count: 4000), isolated: false)
        #expect(silent.levels == [Double](repeating: 0, count: 50) && silent.strengths == silent.levels)
        #expect(VoiceMeasure(samples: [0.5], isolated: false).levels.isEmpty)
        #expect(Tempo.estimate(samples: [], rate: 400) == .none)
        #expect(Tempo.estimate(samples: [Float](repeating: 0, count: 4000), rate: 400) == .none)
    }

    @Test func clicksGiveTheirTempoAndPhase() {
        var clicks = [Float](repeating: 0, count: 12_000)
        for beat in stride(from: 100, to: clicks.count - 10, by: 200) { for i in 0..<10 { clicks[beat + i] = 0.8 } }
        let tempo = Tempo.estimate(samples: clicks, rate: 400)
        // Every beat and every other beat score alike; like the Python, the slower one wins.
        #expect(tempo == Tempo(bpm: 60, phase: 0.25, confidence: 13))
    }

    static func request(events: String, extra: String = "", mixed: Bool = false, f0: String = "300") -> Data {
        let row = { (v: String) in "[" + [String](repeating: v, count: 100).joined(separator: ",") + "]" }
        return Data("""
        {"mixed": \(mixed), "timeline": {"schema": "protoke.acoustic-performance/2", "sampleRate": 44100, "events": [\(events)],
         "channels": {"origin": 0.005, "hop": 0.01, "level": \(row("-14")), "f0": \(row(f0)), "voicing": \(row("0.8")), "high": \(row("-35")),
          "low": \(row("-12")), "flatness": \(row("-24")), "centroid": \(row("950"))}}\(extra)}
        """.utf8)
    }
    static let event = #"{"start": 0.105, "end": 0.805, "detectionConfidence": 0.75, "articulationOnsets": [0.405], "unvoiced": []"#

    static func field(_ name: String, _ data: Data) throws -> [Double] {
        let answer = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let bytes = try #require(Data(base64Encoded: answer[name] as? String ?? "!"))
        return bytes.withUnsafeBytes { raw in stride(from: 0, to: raw.count, by: 8).map { raw.loadUnaligned(fromByteOffset: $0, as: Double.self) } }
    }

    @Test func anEventWithoutWordsStillMovesTheFaceWhenTheVoiceIsAlone() throws {
        let alone = try VoiceRequest.evidence(Self.request(events: Self.event + #", "linkedWords": []}"#))
        #expect(try Self.field("activity", alone).filter { $0 == 0.75 }.count == 70)
        #expect(try Self.field("attack", alone)[40] == 0.75)
        // In a full mix the same quiet event may be an instrument, unless words confirm it.
        let mixed = try VoiceRequest.evidence(Self.request(events: Self.event + "}", mixed: true))
        #expect(try Self.field("activity", mixed).allSatisfy { $0 == 0 })
        let sung = try VoiceRequest.evidence(Self.request(events: Self.event + #", "linkedWords": ["w1"]}"#, mixed: true))
        #expect(try Self.field("activity", sung).contains(0.75))
    }

    @Test func damagedEvidenceIsRefusedNotGuessed() {
        for data in [Self.request(events: "", f0: "null"), Data("{}".utf8), Self.request(events: #"{"start": 1}"#),
                     Self.request(events: "", extra: #", "structure": {"grid": 0.1}"#)] {
            #expect(throws: (any Error).self) { try VoiceRequest.evidence(data) }
        }
        #expect(throws: (any Error).self) { try VoiceRequest.shared(Data(#"{"stepUs": 0, "offsetUs": 0, "durationUs": 1, "intensity": [1], "activity": [1]}"#.utf8)) }
    }

    @Test func sharedVoiceIsZeroOutsideItsSource() throws {
        let data = try VoiceRequest.shared(Data(#"{"stepUs": 20000, "offsetUs": 40000, "durationUs": 160000, "intensity": [1, 0.5, 0.25], "activity": [1, 1, 1]}"#.utf8))
        #expect(try Self.field("levels", data) == [0, 0, 1, 0.5, 0.25, 0, 0, 0])
    }
}
