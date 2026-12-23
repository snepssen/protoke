import CPlatform
import Foundation

/// Runs one native helper (`protokepilot`, `protokealign`, `protokerender`)
/// with a deadline and cooperative cancellation. Standard output is
/// discarded unless asked for; the end of standard error is kept so a
/// failure can be explained. Cancelling the calling task terminates the
/// helper, then kills it if it has not left within two seconds.
public struct HelperProcess: Sendable {
    public struct Failure: LocalizedError, Sendable {
        public enum Kind: Sendable, Equatable { case launch, exit(Int32), timeout, cancelled }
        public let kind: Kind
        public let detail: String
        public var errorDescription: String? {
            switch kind {
            case .launch: "The helper could not start: \(detail)"
            case .exit(let code): "The helper stopped with status \(code)." + (detail.isEmpty ? "" : " \(detail)")
            case .timeout: "The helper did not finish in time."
            case .cancelled: "Cancelled."
            }
        }
    }

    public struct Result: Sendable {
        public let output: Data
        public let errorTail: String
        public let seconds: Double
    }

    public let executable: URL
    public let arguments: [String]
    public var environment: [String: String]?
    public var timeout: Double
    public var captureOutput: Bool

    public init(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                timeout: Double = 180, captureOutput: Bool = false) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
        self.captureOutput = captureOutput
    }

    public func run() async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let output = Pipe(), errors = Pipe()
        process.standardOutput = captureOutput ? output : FileHandle.nullDevice
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let collected = Collector()
        if captureOutput {
            output.fileHandleForReading.readabilityHandler = { handle in collected.append(out: handle.availableData) }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in collected.append(err: handle.availableData) }
        let started = Date()
        let finished = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished.continuation.yield($0.terminationStatus); finished.continuation.finish() }
        do { try process.run() } catch { throw Failure(kind: .launch, detail: error.localizedDescription) }

        let outcome: Failure.Kind? = await withTaskCancellationHandler {
            await withTaskGroup(of: Failure.Kind?.self) { group in
                group.addTask {
                    for await status in finished.stream { return status == 0 ? nil : .exit(status) }
                    return nil
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(timeout))
                    return Task.isCancelled ? nil : .timeout
                }
                let first = await group.next()!
                if first == .timeout { Self.stop(process) }
                group.cancelAll()
                return first
            }
        } onCancel: {
            Self.stop(process)
        }
        process.waitUntilExit()
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        // Drain what arrived between the last handler call and exit.
        if captureOutput { collected.append(out: Self.waiting(in: output.fileHandleForReading)) }
        collected.append(err: Self.waiting(in: errors.fileHandleForReading))
        let tail = collected.errorTail
        if Task.isCancelled { throw Failure(kind: .cancelled, detail: "") }
        if let outcome { throw Failure(kind: outcome, detail: tail) }
        return Result(output: collected.output, errorTail: tail, seconds: Date().timeIntervalSince(started))
    }

    /// Runs a quick tool while the caller waits, and answers what it printed when that is captured. Its messages are dropped.
    @discardableResult
    public func runAndWait() throws -> Data {
        let process = Process(), done = DispatchSemaphore(value: 0), output = Pipe(), collected = Collector(), read = DispatchGroup()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardOutput = captureOutput ? output : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { throw Failure(kind: .launch, detail: error.localizedDescription) }
        if captureOutput { DispatchQueue.global().async(group: read) { collected.append(out: output.fileHandleForReading.readDataToEndOfFile()) } }
        if done.wait(timeout: .now() + timeout) == .timedOut { Self.stop(process); throw Failure(kind: .timeout, detail: "") }
        if process.terminationStatus != 0 { throw Failure(kind: .exit(process.terminationStatus), detail: "") }
        // Something it started may still hold the pipe open.
        if captureOutput, read.wait(timeout: .now() + 5) == .timedOut { throw Failure(kind: .timeout, detail: "") }
        return collected.output
    }

    /// What is in the pipe now. The end may never come: something the helper started can still hold the pipe open.
    package static func waiting(in handle: FileHandle) -> Data {
        #if os(Windows)
        // A pipe without a writer ends at once. One that is still held is left after a moment.
        let found = Collector(), read = DispatchGroup()
        DispatchQueue.global().async(group: read) { found.append(out: handle.readDataToEndOfFile()) }
        _ = read.wait(timeout: .now() + 1)
        return found.output
        #else
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var found = Data(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &bytes, bytes.count)
            if count > 0 { found.append(contentsOf: bytes[..<count]) } else if count == 0 || errno != EINTR { return found }
        }
        #endif
    }

    package static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { protoke_kill(Int64(pid)) }
        }
    }

    package final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data(), err = Data()
        package init() {}
        package func append(out data: Data) { lock.lock(); out.append(data); lock.unlock() }
        package func append(err data: Data) {
            lock.lock()
            err.append(data)
            if err.count > 16_384 { err = err.suffix(8_192) }
            lock.unlock()
        }
        var output: Data { lock.lock(); defer { lock.unlock() }; return out }
        package var errorTail: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: err.suffix(2_048), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
