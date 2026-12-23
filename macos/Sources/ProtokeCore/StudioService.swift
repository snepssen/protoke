import Foundation

/// A render service tied to its native client's standard-input pipe.
public final class StudioService: Sendable {
    public let api: StudioAPI
    private let process: Process
    private let input: FileHandle
    private let directory: URL

    public var isRunning: Bool { process.isRunning }

    private init(api: StudioAPI, process: Process, input: FileHandle, directory: URL) {
        self.api = api
        self.process = process
        self.input = input
        self.directory = directory
    }

    deinit {
        try? input.close()
        try? FileManager.default.removeItem(at: directory)
    }

    public static func launch(
        backend: URL, python: URL, environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> StudioService {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("Protoke-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let ready = folder.appendingPathComponent("ready.json")
        let log = folder.appendingPathComponent("service.log")
        let lifetime = Pipe()
        do {
            try Data().write(to: log)
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }

            let process = Process()
            process.executableURL = python
            process.arguments = ["-B", "-u", backend.appendingPathComponent("app.py").path,
                                 "--native-service", ready.path]
            process.currentDirectoryURL = backend
            process.environment = environment
            process.standardInput = lifetime
            process.standardOutput = output
            process.standardError = output
            try process.run()
            for _ in 0..<200 {
                if let data = try? Data(contentsOf: ready) {
                    let api = try JSONDecoder().decode(StudioAPI.self, from: data)
                    return StudioService(api: api, process: process, input: lifetime.fileHandleForWriting,
                                         directory: folder)
                }
                if !process.isRunning { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let tail = String(((try? String(contentsOf: log, encoding: .utf8)) ?? "").suffix(600))
            throw StudioAPI.Failure.request(tail.isEmpty ? "The render service did not start in time." : tail)
        } catch {
            try? lifetime.fileHandleForWriting.close()
            try? files.removeItem(at: folder)
            throw error
        }
    }
}
