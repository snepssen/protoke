import Darwin
import Foundation
import ProtokeComposition
import ProtokeMetal

private final class RenderCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var signals: [any DispatchSourceSignal] = []

    init() {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.value = true }
            }
            source.activate()
            signals.append(source)
        }
    }

    var stopped: Bool { lock.withLock { value } }
}

@main
struct RenderCLI {
    static func main() {
        do {
            try render(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func render(_ args: [String]) throws {
        if args == ["--probe-metal"] || args == ["--probe-h264"] || args == ["--probe"] {
            guard SystemProbe.metalAvailable else { throw RenderFailure.unavailable("Metal is unavailable on this Mac.") }
            if args == ["--probe"] && MetalCompositor.libassPath() == nil {
                throw RenderFailure.unavailable("The local libass runtime is unavailable.")
            }
            if args == ["--probe-h264"] && !SystemProbe.hardwareH264 {
                throw RenderFailure.unavailable("The host does not advertise an H.264 hardware encoder.")
            }
            print("available")
            return
        }
        guard let path = args.first, !path.hasPrefix("-"), (args.count - 1).isMultiple(of: 2) else {
            throw RenderFailure.resource("Usage: protokerender COMPOSITION [--output VIDEO] [--codec h264|hevc] [--bitrate BPS] [--metrics JSON]")
        }
        var options: [String: String] = [:]
        for index in stride(from: 1, to: args.count, by: 2) {
            let key = args[index]
            guard ["--output", "--codec", "--bitrate", "--metrics"].contains(key), options[key] == nil else {
                throw RenderFailure.resource("Unknown or repeated export option \(key).")
            }
            options[key] = args[index + 1]
        }
        let file = URL(fileURLWithPath: path)
        let composition = try JSONDecoder().decode(Composition.self, from: Data(contentsOf: file))
        let output = options["--output"].map { URL(fileURLWithPath: $0) }
        guard let codec = VideoCodec(rawValue: options["--codec"] ?? "h264"),
              let bitrate = Int(options["--bitrate"] ?? "12000000"), (100_000...100_000_000).contains(bitrate) else {
            throw RenderFailure.encoder("Select a supported codec and bitrate.")
        }
        if let output, FileManager.default.fileExists(atPath: output.path) {
            throw RenderFailure.resource("The native video staging file already exists.")
        }
        let cancellation = RenderCancellation()
        let metrics = try VideoExport.run(composition: composition, baseURL: file.deletingLastPathComponent(),
                                           output: output, codec: codec, bitrate: bitrate,
                                           cancelled: { cancellation.stopped }, progress: { time in
            FileHandle.standardOutput.write(Data("out_time_ms=\(time)\n".utf8))
        })
        if let metricsPath = options["--metrics"] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(metrics).write(to: URL(fileURLWithPath: metricsPath), options: .atomic)
        }
    }
}
