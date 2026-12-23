import Foundation

/// Runs one of Protoke's analysers, which report progress as lines on
/// standard error. Cancelling the calling task ends the tool first. There is
/// no deadline: how long an analysis takes depends on the song.
package struct LineTool: Sendable {
    let command: [String], input: Data?, environment: [String: String]?

    /// - input: what the tool reads from standard input.
    package init(_ command: [String], input: Data? = nil, environment: [String: String]? = nil) {
        (self.command, self.input, self.environment) = (command, input, environment)
    }

    /// - line: receives each line as it arrives, on a thread of its own.
    package func run(line: @escaping @Sendable (String) -> Void) async throws -> (status: Int32, output: Data) {
        try Task.checkCancellation()
        let process = Process(), errors = Pipe(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-tool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Files, because samples and answers are larger than a pipe holds.
        let answer = folder.appendingPathComponent("answer")
        try Data().write(to: answer)
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        if let environment { process.environment = environment }
        process.standardOutput = try FileHandle(forWritingTo: answer)
        process.standardError = errors
        if let input {
            let source = folder.appendingPathComponent("input")
            try input.write(to: source)
            process.standardInput = try FileHandle(forReadingFrom: source)
        } else { process.standardInput = FileHandle.nullDevice }

        let (ended, exit) = AsyncStream<Void>.makeStream(), (read, reader) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exit.finish() }
        do { try process.run() } catch { throw HelperProcess.Failure(kind: .launch, detail: error.localizedDescription) }
        let messages = errors.fileHandleForReading
        Thread.detachNewThread {
            var rest = Data()
            while case let part = messages.availableData, !part.isEmpty {
                rest.append(part)
                // Progress may stay on one line of a terminal.
                while let end = rest.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    line(String(decoding: rest[rest.startIndex..<end], as: UTF8.self))
                    rest = Data(rest[rest.index(after: end)...])
                }
            }
            if !rest.isEmpty { line(String(decoding: rest, as: UTF8.self)) }
            reader.finish()
        }
        await withTaskCancellationHandler {
            // A cancelled task leaves these loops at once, before the tool has.
            for await _ in ended {}
            for await _ in read {}
        } onCancel: { HelperProcess.stop(process) }
        process.waitUntilExit()
        try Task.checkCancellation()
        return (process.terminationStatus, try Data(contentsOf: answer))
    }
}
