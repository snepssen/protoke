import Foundation

struct Conv: Decodable {
    let inputs: Int
    let outputs: Int
    let kernel: Int
    let dilation: Int
    let weights: [Float]
    let bias: [Float]

    func evaluate(_ signal: [Float], frameCount: Int, activation: Bool) -> [Float] {
        var result = [Float](repeating: 0, count: frameCount * outputs)
        for t in 0..<frameCount {
            for out in 0..<outputs {
                var value = bias[out]
                let firstWeight = out * inputs * kernel
                for tap in 0..<kernel {
                    let sourceFrame = t + (tap - kernel / 2) * dilation
                    guard sourceFrame >= 0 && sourceFrame < frameCount else { continue }
                    let source = sourceFrame * inputs
                    for channel in 0..<inputs {
                        value += signal[source + channel] * weights[firstWeight + channel * kernel + tap]
                    }
                }
                result[t * outputs + out] = activation ? value / (1 + exp(-value)) : value
            }
        }
        return result
    }
}

struct Network: Decodable {
    let mean: [Float]
    let scale: [Float]
    let layers: [Conv]

    func evaluate(_ input: [Float], first: Int, last: Int) -> [Float] {
        let width = mean.count
        let frameCount = last - first
        var signal = [Float](repeating: 0, count: frameCount * width)
        for frame in 0..<frameCount {
            for channel in 0..<width {
                let x = input[(first + frame) * width + channel]
                signal[frame * width + channel] = min(5, max(-5, (x - mean[channel]) / scale[channel]))
            }
        }
        for (i, layer) in layers.enumerated() {
            signal = layer.evaluate(signal, frameCount: frameCount, activation: i + 1 < layers.count)
        }
        return signal.map { 1 / (1 + exp(-$0)) }
    }
}

struct Fixture: Decodable {
    let id: String
    let fold: String
}

struct Manifest: Decodable {
    let models: [String: Network]
    let fixtures: [Fixture]
}

func reflect(_ i: Int, _ count: Int) -> Int {
    let cycle = 2 * count
    let j = ((i % cycle) + cycle) % cycle
    return j < count ? j : cycle - j - 1
}

func chunk(_ signal: [Float], model: Network, first: Int, last: Int) -> [Float] {
    let width = model.mean.count
    let count = signal.count / width
    let channels = 5
    let radius = model.layers.reduce(0) { $0 + $1.kernel / 2 * $1.dilation }
    let lower = max(0, first - 6 - radius - 8)
    let upper = min(count, last + 6 + radius + 8)
    let coherence = model.evaluate(signal, first: lower, last: upper)
    let support = [0.24, 0.40, 0.24, 0.09, 0.03]
    let kernel = (-6...6).map { exp(-0.5 * pow(Double($0) / 1.5, 2)) }
    let sum = kernel.reduce(0, +)
    let intermediateStart = max(0, first - 6)
    let intermediateEnd = min(count, last + 6)
    var gated = [Double]()
    for t in intermediateStart..<intermediateEnd {
        var coherenceMean = 0.0
        for c in 0..<channels {
            coherenceMean += Double(coherence[(t - lower) * channels + c]) * support[c]
        }
        let level = (-8...8).map { signal[reflect(t + $0, count) * width] }.max()!
        let gate = Double(min(1, max(0, (level + 62) / 30)))
        gated.append((1 - coherenceMean) * gate)
    }
    var result = [Float]()
    result.reserveCapacity((last - first) * 6)
    for t in first..<last {
        let index = (t - lower) * channels
        result.append(contentsOf: coherence[index..<index + channels])
        var smoothed = 0.0
        for tap in -6...6 {
            smoothed += gated[reflect(t + tap, count) - intermediateStart] * kernel[tap + 6]
        }
        result.append(Float(smoothed / sum))
    }
    return result
}

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let blockSize = Int(CommandLine.arguments[2])!
let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
for fixture in manifest.fixtures {
    let model = manifest.models[fixture.fold]!
    let source = try Data(contentsOf: root.appendingPathComponent(fixture.id + ".f32"))
    let signal = source.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let count = signal.count / model.mean.count
    let block = blockSize == 0 ? count : blockSize
    let destination = root.appendingPathComponent(fixture.id + ".swift-" + String(blockSize) + ".f32")
    try Data().write(to: destination)
    let stream = try FileHandle(forWritingTo: destination)
    for first in stride(from: 0, to: count, by: block) {
        let values = chunk(signal, model: model, first: first, last: min(count, first + block))
        try values.withUnsafeBufferPointer { try stream.write(contentsOf: Data(buffer: $0)) }
    }
    try stream.close()
}
