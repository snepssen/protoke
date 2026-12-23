import CGtk
import Foundation
import Glibc
import ProtokeCore

struct PreviewFrame: Sendable {
    let width: Int
    let height: Int
    let pixels: Data
    let milliseconds: Double
}

final class PreviewRenderer: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffered = Data()
    private let queue = DispatchQueue(label: "protoke.preview")
    private let lock = NSLock()

    init(binary: String, recipe: String) throws {
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [recipe, "--preview-session"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    deinit { close() }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if process.isRunning { process.terminate() }
    }

    private func transact(_ message: StudioSettings) throws -> StudioSettings {
        var bytes = try JSONEncoder().encode(message)
        bytes.append(10)
        try input.fileHandleForWriting.write(contentsOf: bytes)
        while true {
            if let last = buffered.firstIndex(of: 10), last - buffered.startIndex < 4096 {
                let header = buffered.prefix(upTo: last)
                buffered.removeSubrange(...last)
                return try JSONDecoder().decode(StudioSettings.self, from: header)
            }
            if buffered.count >= 4096 { break }
            try read()
        }
        throw StudioAPI.Failure.request("The preview header was invalid.")
    }

    private func read() throws {
        // A pipe read must return the available bytes, including the final
        // short block of a frame while the child awaits the next command.
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let descriptor = output.fileHandleForReading.fileDescriptor
        var count: Int
        repeat {
            count = chunk.withUnsafeMutableBytes { Glibc.read(descriptor, $0.baseAddress, $0.count) }
        } while count < 0 && errno == EINTR
        guard count > 0 else { throw StudioAPI.Failure.request("The preview renderer stopped.") }
        buffered.append(contentsOf: chunk.prefix(count))
    }

    func render(id: Int, time: Int, width: Int, height: Int, intensity: Double, patch: JSONValue?,
                complete: @escaping (Result<PreviewFrame, Error>) -> Void) {
        queue.async { [self] in
            let result = Result {
                if let patch {
                    let reply = try transact(["op": .string("patch"), "id": .number(Double(id)), "patch": patch])
                    guard reply["patched"]?.flag == true else {
                        throw StudioAPI.Failure.request("The renderer declined the modulation update.")
                    }
                }
                let header = try transact(["op": .string("frame"), "id": .number(Double(id)),
                                          "size": .array([.number(Double(width)), .number(Double(height))]),
                                          "time": .number(Double(time)), "intensity": .number(intensity)])
                let count = width * height * 4
                guard header["id"]?.number == Double(id), header["width"]?.number == Double(width),
                      header["height"]?.number == Double(height), header["bytes"]?.number == Double(count) else {
                    throw StudioAPI.Failure.request("The renderer returned an unexpected preview frame.")
                }
                while buffered.count < count { try read() }
                let pixels = Data(buffered.prefix(count))
                buffered.removeFirst(count)
                return PreviewFrame(width: width, height: height, pixels: pixels,
                                    milliseconds: header["renderMilliseconds"]?.number ?? 0)
            }
            onGTK { complete(result) }
        }
    }
}

