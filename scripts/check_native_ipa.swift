import Foundation
import CryptoKit
import OnnxRuntimeBindings

/// CPU parity probe against a preprocessed float32 window from the research runner.
/// Build with the local ONNX Runtime Swift package or Voice Forge release objects.
enum ProbeError: Error { case usage, incompatibleInputs, missingOutput }

guard (4...7).contains(CommandLine.arguments.count) else { throw ProbeError.usage }
let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
let window = CommandLine.arguments.count > 4 ? Int(CommandLine.arguments[4]) ?? 0 : input.count / 4
let threads = CommandLine.arguments.count > 5 ? Int32(CommandLine.arguments[5]) ?? 0 : 4
let optimization = CommandLine.arguments.count > 6 ? CommandLine.arguments[6] : "all"
guard !input.isEmpty, (400...960_000).contains(window), input.count.isMultiple(of: 4 * window),
      (1...16).contains(threads), ["all", "none"].contains(optimization) else { throw ProbeError.incompatibleInputs }
let destination = URL(fileURLWithPath: CommandLine.arguments[3])
let env = try ORTEnv(loggingLevel: .warning)
let options = try ORTSessionOptions()
try options.setIntraOpNumThreads(threads)
try options.setGraphOptimizationLevel(optimization == "none" ? .none : .all)
let session = try ORTSession(env: env, modelPath: CommandLine.arguments[1], sessionOptions: options)
guard try session.inputNames() == ["input_values"], try session.outputNames().contains("logits") else {
    throw ProbeError.incompatibleInputs
}
let clock = ContinuousClock.now
var output = Data()
var hashes = [String]()
var shapes = [[Int]]()
for offset in stride(from: 0, to: input.count, by: window * 4) {
    let pcm = input.subdata(in: offset..<offset + window * 4)
    hashes.append(SHA256.hash(data: pcm).map { String(format: "%02x", $0) }.joined())
    let tensor = try ORTValue(tensorData: NSMutableData(data: pcm), elementType: .float, shape: [1, NSNumber(value: window)])
    let result = try session.run(withInputs: ["input_values": tensor], outputNames: ["logits"], runOptions: nil)
    guard let logits = result["logits"] else { throw ProbeError.missingOutput }
    shapes.append(try logits.tensorTypeAndShapeInfo().shape.map(\.intValue))
    output.append(try logits.tensorData() as Data)
}
try output.write(to: destination, options: .withoutOverwriting)
let metadata: [String: Any] = ["runtime": ORTVersion() ?? "unknown", "configuration": optimization,
    "threads": threads, "inputShape": [1, window], "inputSHA256": hashes, "outputShapes": shapes,
    "elapsed": clock.duration(to: .now).description]
print(String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self))
