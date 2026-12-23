import CPlatform
import Foundation

/// Runs the renderer or FFmpeg for a video (`app.run_encoder`). A source, when
/// there is one, writes its frames straight into the tool. Cancelling the
/// calling task stops both. There is no deadline: a long song takes long.
package struct VideoTool: Sendable {
    package struct Failure: LocalizedError, Sendable {
        /// A code of the support log, such as `ENCODE.FAILED`.
        package let code: String
        let message: String
        package var errorDescription: String? { "\(code) · \(message)" }
    }

    let name: String, command: [String], source: [String]?

    /// - name: what to call the tool when it fails.
    package init(_ name: String, _ command: [String], from source: [String]? = nil) {
        (self.name, self.command, self.source) = (name, command, source)
    }

    /// - progress: receives how many seconds of the video are done.
    package func run(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        let tool = Process(), feeder = source == nil ? nil : Process()
        let messages = HelperProcess.Collector(), sourceMessages = HelperProcess.Collector(), lines = Lines(progress)
        let output = Pipe(), errors = Pipe(), sourceErrors = Pipe(), frames = Pipe()
        tool.executableURL = URL(fileURLWithPath: command[0])
        tool.arguments = Array(command.dropFirst())
        tool.standardOutput = output
        tool.standardError = errors
        tool.standardInput = feeder == nil ? FileHandle.nullDevice : frames
        if let feeder, let source {
            feeder.executableURL = URL(fileURLWithPath: source[0])
            feeder.arguments = Array(source.dropFirst())
            feeder.standardInput = FileHandle.nullDevice
            feeder.standardOutput = frames
            feeder.standardError = sourceErrors
        }
        output.fileHandleForReading.readabilityHandler = { lines.append($0.availableData) }
        errors.fileHandleForReading.readabilityHandler = { messages.append(err: $0.availableData) }
        sourceErrors.fileHandleForReading.readabilityHandler = { sourceMessages.append(err: $0.availableData) }
        defer { for pipe in [output, errors, sourceErrors] { pipe.fileHandleForReading.readabilityHandler = nil } }

        let ended = Self.exit(of: tool), sourceEnded = feeder.map(Self.exit)
        do {
            try feeder?.run()
            try tool.run()
        } catch {
            if let feeder, feeder.isRunning { HelperProcess.stop(feeder) }
            throw Failure(code: feeder != nil || name == "Native rendering" ? "RENDER.FAILED" : "ENCODE.FAILED", message: "\(name) could not start. \(error.localizedDescription)")
        }
        // The tool sees the end of the frames only when nobody else holds the pipe.
        if feeder != nil {
            try? frames.fileHandleForReading.close()
            try? frames.fileHandleForWriting.close()
        }
        await withTaskCancellationHandler {
            await Self.wait(for: ended)
            guard let feeder, let sourceEnded else { return }
            if tool.terminationStatus != 0 { HelperProcess.stop(feeder) }
            let late = Task {
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled { HelperProcess.stop(feeder) }
            }
            await Self.wait(for: sourceEnded)
            late.cancel()
        } onCancel: {
            HelperProcess.stop(tool)
            if let feeder { HelperProcess.stop(feeder) }
        }
        tool.waitUntilExit()
        feeder?.waitUntilExit()
        try Task.checkCancellation()
        let failed = feeder.map { $0.terminationStatus != 0 } ?? false
        guard tool.terminationStatus != 0 || failed else { return }
        for (pipe, collector) in [(errors, messages), (sourceErrors, sourceMessages)] where pipe === errors || feeder != nil {
            pipe.fileHandleForReading.readabilityHandler = nil
            collector.append(err: HelperProcess.waiting(in: pipe.fileHandleForReading))
        }
        throw Self.explain(name, tool: String(messages.errorTail.suffix(800)), source: String(sourceMessages.errorTail.suffix(1600)), toolFailed: tool.terminationStatus != 0)
    }

    static func explain(_ name: String, tool: String, source: String, toolFailed: Bool) -> Failure {
        let reason = source.isEmpty ? tool : source, text = reason.lowercased()
        // A renderer that lost its encoder reports a broken pipe. The encoder is the cause then.
        if toolFailed, !tool.isEmpty, text.contains("broken pipe") { return Failure(code: "ENCODE.FAILED", message: "\(name) failed. \(tool)") }
        let code = ["device lost", "device removed", "device hung"].contains(where: text.contains) ? "RENDER.DEVICE_LOST"
            : text.contains("shader") ? "RENDER.SHADER" : text.contains("out of memory") ? "RENDER.MEMORY"
            : !source.isEmpty || name == "Native rendering" ? "RENDER.FAILED" : "ENCODE.FAILED"
        return Failure(code: code, message: "\(name) failed. \(reason)")
    }

    /// A cancelled task leaves such a loop at once, before the program has ended. This one waits for the program:
    /// asking a running one for its exit status ends the whole app.
    private static func wait(for end: AsyncStream<Void>) async {
        await Task { for await _ in end {} }.value
    }

    private static func exit(of process: Process) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in continuation.finish() }
        return stream
    }

    /// Finds FFmpeg's `out_time_ms=` lines, which are in microseconds.
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock(), progress: (@Sendable (Double) -> Void)?
        private var rest = Data()
        init(_ progress: (@Sendable (Double) -> Void)?) { self.progress = progress }
        func append(_ data: Data) {
            guard let progress else { return }
            lock.lock()
            rest.append(data)
            var latest: Double?
            while let end = rest.firstIndex(of: 0x0A) {
                let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                rest = Data(rest[rest.index(after: end)...])
                if line.hasPrefix("out_time_ms="), let time = Double(line.dropFirst(12)) { latest = time / 1_000_000 }
            }
            lock.unlock()
            if let latest { progress(latest) }
        }
    }
}

/// Where a finished video goes when a file already has its name (`app.publish_video`).
package enum VideoFile {
    package struct Exists: LocalizedError {
        let name: String
        package init(name: String) { self.name = name }
        package var errorDescription: String? { "\(name) already exists. Choose how to handle it." }
    }

    /// Moves a complete video to its name in one step, so a partial one is never seen there.
    /// - policy: `replace`, `keep` (a number is added), or anything else to refuse an existing file.
    package static func publish(_ staged: String, to destination: String, policy: String) throws -> String {
        func failure(_ code: Int32) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        if policy == "replace" {
            let code = protoke_rename(staged, destination)
            guard code == 0 else { throw failure(code) }
            return destination
        }
        let suffix = "." + (destination as NSString).pathExtension, stem = (destination as NSString).deletingPathExtension
        var attempt = destination, number = 2
        while true {
            var code = protoke_link(staged, attempt)
            if code == 0 { return attempt }
            if code == EPERM {
                // Removable volumes may not support hard links. The name is reserved first.
                code = protoke_create(attempt, 1, 0o644)
                if code == 0 {
                    code = protoke_rename(staged, attempt)
                    if code == 0 { return attempt }
                    _ = protoke_remove(attempt)
                    throw failure(code)
                }
            }
            guard code == EEXIST else { throw failure(code) }
            guard policy == "keep" else { throw Exists(name: (destination as NSString).lastPathComponent) }
            attempt = "\(stem) (\(number))\(suffix)"
            number += 1
        }
    }
}
