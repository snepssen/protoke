import Foundation
import ProtokeMLX
import ProtokeRecognition

// Speech recognition on Apple silicon's GPU. A tool of its own, so `protoke`,
// which runs for every edit, does not load MLX.
let usage = """
Usage: protokehear recognise --model FOLDER [--tokens] FILE|-    words from 32-bit float mono samples at 16 kHz
       protokehear runtime                                        whether MLX can run here
"""

func fail(_ message: String, code: Int32 = 2) -> Never {
    if code == 2 { FileHandle.standardError.write(Data((message + "\n").utf8)) } else { emit(["error": message]) }
    exit(code)
}

func emit(_ value: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else { fail(usage) }
switch arguments.removeFirst() {
case "runtime":
    let problem = ParakeetMLX.problem()
    emit(problem.map { ["found": false, "version": ParakeetMLX.runtimeVersion, "error": $0] } ?? ["found": true, "version": ParakeetMLX.runtimeVersion])
case "recognise":
    let withTokens = arguments.contains("--tokens")
    arguments.removeAll { $0 == "--tokens" }
    guard arguments.count == 3, arguments[0] == "--model" else { fail(usage) }
    do {
        if let problem = ParakeetMLX.problem() { fail(problem, code: 1) }
        let data = arguments[2] == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        guard !data.isEmpty, data.count % 4 == 0 else { fail("The samples must be 32-bit floats.", code: 1) }
        let samples = data.withUnsafeBytes { bytes in
            (0..<bytes.count / 4).map { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        // Progress goes to stderr, one `progress:FRACTION MESSAGE` per line.
        func report(_ fraction: Double, _ message: String) { FileHandle.standardError.write(Data("progress:\(fraction) \(message)\n".utf8)) }
        report(0.06, "Loading the speech model")
        let engine = try ParakeetMLX(model: URL(fileURLWithPath: arguments[1]))
        let transcript = try engine.transcribe(samples, progress: report)
        var answer: [String: Any] = ["runtime": ParakeetMLX.runtimeVersion,
                                     "words": transcript.words.map { ["text": $0.text, "start": $0.start, "end": $0.end] as [String: Any] }]
        if withTokens {
            let list = { (tokens: [HeardToken]) in tokens.map { [$0.id, $0.start, $0.duration] as [Any] } }
            answer["joined"] = list(transcript.joined)
            answer["sections"] = transcript.sections.map(list)
        }
        emit(answer)
    } catch {
        fail(error.localizedDescription, code: 1)
    }
default: fail(usage)
}
