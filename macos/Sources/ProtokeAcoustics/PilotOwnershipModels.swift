import Foundation

struct PilotOwnershipModels: Decodable {
    struct Tree: Decodable {
        let left: [Int]
        let right: [Int]
        let feature: [Int]
        let threshold: [Double]
        let probability: [Double]

        func valid(width: Int, outputs: Int) -> Bool {
            let count = left.count
            return count > 0 && right.count == count && feature.count == count &&
                threshold.count == count && probability.count == count * outputs &&
                left.indices.allSatisfy { i in
                    if left[i] == -1 { return right[i] == -1 }
                    return left[i] > i && left[i] < count && right[i] > i && right[i] < count &&
                        (0..<width).contains(feature[i])
                }
        }
    }

    struct Logistic: Decodable {
        let mean: [Double], scale: [Double], weights: [Double]
        let intercept: Double

        func valid(_ width: Int) -> Bool {
            mean.count == width && scale.count == width && weights.count == width && scale.allSatisfy { $0 > 0 }
        }

        func predict(_ x: [Double]) -> Double {
            var z = intercept
            for i in x.indices { z += (x[i] - mean[i]) / scale[i] * weights[i] }
            return 1 / (1 + exp(-max(-60,min(60,z))))
        }
    }

    struct Identity: Decodable {
        let mean: [Double], scale: [Double], weights: [[Double]], bias: [Double]

        func valid(_ width: Int) -> Bool {
            mean.count == width && scale.count == width && scale.allSatisfy { $0 > 0 } &&
                weights.count == 5 && weights.allSatisfy { $0.count == width } && bias.count == 5
        }

        func predict(_ x: [Double]) -> [Double] {
            let standardized = x.indices.map { (x[$0] - mean[$0]) / scale[$0] }
            let logits = zip(weights,bias).map { v, b in zip(v,standardized).reduce(b) { $0 + $1.0 * $1.1 } }
            let top = logits.max()!
            let exponents = logits.map { exp($0 - top) }
            let total = exponents.reduce(0,+)
            return exponents.map { $0 / total }
        }
    }

    let schema: String
    let state: PilotModelBundle.Network
    let endpoint: [Tree]
    let families: [[Tree]]
    let ownership: [[Logistic]]
    let isolated: Identity
    let temporal: Identity
    let noveltyFloor: Float
    let spelling: [String:String]
    let reductions: [String:[[String]]]

    static func load(_ file: URL) throws -> Self {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size < 40_000_000 else { throw NativeAcousticPilot.Failure.model }
        let m = try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
        guard m.schema == "protoke.e24.weights/1", m.state.valid(input:53,output:5),
              m.endpoint.count == 80, m.endpoint.allSatisfy({ $0.valid(width:83,outputs:2) }),
              m.families.count == 5, m.families.allSatisfy({ $0.count == 48 &&
                  $0.allSatisfy { $0.valid(width:169,outputs:1) } }),
              m.ownership.count == 7, m.ownership.allSatisfy({ $0.count == 3 &&
                  $0[0].valid(30) && $0[1].valid(30) && $0[2].valid(23) }),
              m.isolated.valid(76), m.temporal.valid(229), m.noveltyFloor > 0,
              m.reductions.values.allSatisfy({ $0.allSatisfy { $0.count == 2 } })
        else { throw NativeAcousticPilot.Failure.model }
        return m
    }

    func forest(_ trees: [Tree], _ x: [Float], outputs: Int) -> [Double] {
        var votes = [Double](repeating:0,count:outputs)
        for t in trees {
            var i = 0
            while t.left[i] != -1 {
                i = Double(x[t.feature[i]]) <= t.threshold[i] ? t.left[i] : t.right[i]
            }
            for j in votes.indices { votes[j] += t.probability[i*outputs+j] }
        }
        return votes.map { $0 / Double(trees.count) }
    }

    func predict(_ axis: Int, _ x: [Double]) -> Double {
        ownership.reduce(0) { $0 + $1[axis].predict(x) } / Double(ownership.count)
    }
}
