import Foundation
import ProtokeNumerics

/// JSON in and out for `protoke voice`: channels travel as `Packed` doubles.
public enum VoiceRequest {
    private struct Evidence: Decodable {
        let timeline: AcousticEvidence.Timeline, mixed: Bool, structure: AcousticEvidence.Structure?
    }

    private static func write(_ fields: [(String, String)]) -> Data {
        Data(("{" + fields.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}").utf8)
    }
    private static func packed(_ values: [Double]) -> String { "\"\(Packed.text(values))\"" }

    public static func measure(_ audio: URL, isolated: Bool) throws -> Data {
        let voice = try VoiceMeasure(audio, isolated: isolated)
        return write([("levels", packed(voice.levels)), ("strengths", packed(voice.strengths))])
    }

    public static func tempo(_ audio: URL, seconds: Double) throws -> Data {
        let tempo = try Tempo.estimate(audio, seconds: seconds)
        return write([("bpm", tempo.bpm.map { "\($0)" } ?? "null"), ("phase", "\(tempo.phase)"), ("confidence", "\(tempo.confidence)")])
    }

    public static func shared(_ request: Data) throws -> Data {
        let voice = try JSONDecoder().decode(SharedVoice.self, from: request).measured()
        return write([("levels", packed(voice.levels)), ("strengths", packed(voice.strengths))])
    }

    public static func evidence(_ request: Data) throws -> Data {
        let question = try JSONDecoder().decode(Evidence.self, from: request)
        let e = try AcousticEvidence(question.timeline, mixed: question.mixed, structure: question.structure)
        let groove = e.groove.map { write([("grid", "\($0.grid)"), ("phases", packed($0.phases)), ("gains", packed($0.gains))]) }
        return write([
            ("times", packed(e.times)), ("levels", packed(e.levels)), ("activity", packed(e.activity)), ("attack", packed(e.attack)),
            ("release", packed(e.release)), ("noise", packed(e.noise.map { $0 ? 1 : 0 })), ("continuity", packed(e.continuity)),
            ("light", packed(e.light)), ("classes", packed(e.classes.map(Double.init))),
            ("tags", "[" + AcousticEvidence.tags.map { "\"\($0)\"" }.joined(separator: ", ") + "]"),
            ("groove", groove.map { String(decoding: $0, as: UTF8.self) } ?? "null"),
        ])
    }
}
