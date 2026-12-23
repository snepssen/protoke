import Foundation
import Testing
@testable import ProtokeCharacter

/// Python `round`, CPython `hypot`, the resting smile, and byte parity with
/// the Python poses, LED track and flat face recorded by `scripts/character_oracle.py`
/// (PROTOKE_CHARACTER_ORACLE names its folder; skipped when absent).
struct VisorMotionTests {
    static let forPosting = Face(eye: Eye([1, 0.55, 1.2, 0.196, 0.25, 0.84])!, mouth: Mouth([0.84, 0, 0.62, 0.42, 0.42, 0.855])!, sharpness: 0.85)

    static func pose(rest: Bool, _ mouth: [Double], hue: Double = 0) -> [Double] {
        [rest ? 1 : 0] + mouth + [1, 1, 0, 0, 0, 0, 0, 0, 0, 0.7, 0.8, hue]
    }

    @Test func roundingMatchesPython() {
        #expect(VisorMotion.rounded(2.675, 2) == 2.67)
        #expect(VisorMotion.rounded(0.0005, 3) == 0.001)
        #expect(VisorMotion.rounded(0.0125, 3) == 0.013)
        #expect(VisorMotion.rounded(-0.00001, 3).sign == .minus)
        #expect(VisorMotion.rounded(1.45, 1) == 1.4)
    }

    @Test func hypotMatchesCPython() {
        #expect(FaceGeometry.hypot(3, 4) == 5)
        #expect(FaceGeometry.hypot(0, 0) == 0)
        #expect(FaceGeometry.hypot(-1e-9, 0) == 1e-9)
    }

    @Test func restingSmileKeepsItsRaisedCorner() {
        let outline = FaceGeometry.mouthOutline(Self.forPosting.mouth, sharpness: 0.85)
        let left = outline.min { $0.x < $1.x }!, right = outline.max { $0.x < $1.x }!
        #expect(right.y < left.y - 20)
    }

    @Test func returningToRestReusesTheRestingPattern() throws {
        let rest = [0.84, 0, 0.62, 0.42, 0.42, 0.855], open = [0.86, 0.9, 0.25, 0, 0, 1]
        let poses = Self.pose(rest: true, rest) + Self.pose(rest: false, open) + Self.pose(rest: true, rest)
        let data = try VisorMotion.compile(Self.forPosting, columns: 36, sampleRate: 48000, fps: 48, poses: poses)
        let track = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let frames = try #require(track["frames"] as? [[Double]])
        #expect(track["patternCount"] as? Int == 2)
        #expect(frames.map { $0[8] } == [0, 1, 0])
    }

    @Test func spellingChoosesMouthShapes() {
        #expect(Visemes.articulations("mommy").map(\.viseme) == ["mm", "oh", "mm", "ee"])
        #expect(Visemes.articulations("shh").map(\.viseme) == ["oo"])
        #expect(Visemes.articulations("100").map(\.viseme) == ["rest"])
        #expect(Visemes.articulations("tkt").map(\.viseme) == ["ll"])
    }

    @Test func blinksRepeatAndStayInsideTheSong() {
        let a = Blinks(duration: 60, seed: 1729, every: 5), b = Blinks(duration: 60, seed: 1729, every: 5)
        let times = stride(from: 0.0, to: 60, by: 0.01).map { $0 }
        #expect(times.map(a.openness) == times.map(b.openness))
        #expect(times.contains { a.openness($0) < 0.2 })
        #expect(a.openness(60) == 1)
    }

    @Test func incompleteRequestsAreRefused() {
        for poses in ["AAAA", "!"] {
            let text = #"{"rest":{"eye":[1,1,1,1,1,1],"mouth":[1,1,1,1,1,1],"sharpness":0},"columns":36,"sampleRate":48000,"fps":48,"poses":"\#(poses)"}"#
            #expect(throws: (any Error).self) { try VisorMotion.answer(Data(text.utf8)) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PROTOKE_CHARACTER_ORACLE"] != nil))
    func everyRecordedTrackMatchesPython() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROTOKE_CHARACTER_ORACLE"]!)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".request.json") }
        #expect(!names.isEmpty)
        let different = try await withThrowingTaskGroup(of: String?.self) { group in
            for name in names {
                group.addTask {
                    let stem = String(name.dropLast(".request.json".count))
                    let request = try Data(contentsOf: folder.appendingPathComponent(name))
                    let answer = try stem.hasPrefix("flat") ? VisorMotion.flat(request) : VisorMotion.answer(request)
                    return try answer == Data(contentsOf: folder.appendingPathComponent(stem + ".expected.json")) ? nil : stem
                }
            }
            return try await group.reduce(into: [String]()) { if let name = $1 { $0.append(name) } }
        }
        #expect(different.sorted() == [])
    }
}
