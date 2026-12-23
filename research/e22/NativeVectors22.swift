import Foundation

struct ClockVector: Decodable {
    let masterRate: Int64
    let origin: Int64
    let localSample: Int64
    let masterSample: Int64
}

struct DescriptorVector: Decodable {
    let tag: String
    let family: String
    let role: String
    let descriptors: [String: Double]
    let expected: Bool

    func corroborated() -> Bool {
        func d(_ name: String) -> Double { descriptors[name]! }
        if role == "onset" {
            return d("directAttack") >= 0.40 && (d("dipDb") >= 6 || d("shapeMotionDb") >= 6)
        }
        guard d("directRelease") >= 0.38 else { return false }
        switch family {
        case "noise":
            return d("fricationLoss") >= 0.12 || (d("highBandDb") <= -6 && d("levelTaperDb") >= 3)
        case "vowel", "nasal":
            if d("continuity50") >= 0.78 && d("voicingLoss") < 0.16 && d("shapeMotionDb") < 7 {
                return false
            }
            return d("voicingLoss") >= 0.16 || d("continuityLoss") >= 0.16 ||
                (d("shapeMotionDb") >= 6 && (d("levelTaperDb") >= 4 || d("directAttack") >= 0.45))
        default:
            return (d("shapeMotionDb") >= 6 || d("dipDb") >= 8) &&
                (d("directAttack") >= 0.35 || d("levelTaperDb") >= 4)
        }
    }
}

struct Vectors: Decodable {
    let clock: [ClockVector]
    let release: [DescriptorVector]
}

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: input))
for v in vectors.clock {
    precondition(v.masterRate > 0 && v.origin + v.localSample == v.masterSample)
}
for v in vectors.release {
    precondition(v.corroborated() == v.expected, v.tag)
}
print("Swift matches \(vectors.clock.count) sample-clock and \(vectors.release.count) endpoint decisions")
