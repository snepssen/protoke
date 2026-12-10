import Foundation
import ProtokeCore

@MainActor
final class NativeService {
    private var process: Process?
    private var lifetime: Pipe?
    private var directory: URL?

    func start() async throws -> StudioAPI {
        stop()
        let files = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let development = Bundle.main.object(forInfoDictionaryKey: "ProtokeDevelopmentRoot") as? String
        let installed = Bundle.main.resourceURL?.appendingPathComponent("Backend").path
        let local = files.currentDirectoryPath
        let roots = [env["PROTOKE_BACKEND"], installed, development, local,
                     URL(fileURLWithPath: local).deletingLastPathComponent().path]
        guard let backend = roots.compactMap({ $0 }).first(where: {
            files.isReadableFile(atPath: $0 + "/app.py")
        }) else {
            throw StudioAPI.Failure.request("Protoke’s bundled render service could not be found.")
        }

        let search = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] +
            (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let virtualEnvironments = [development, backend].compactMap { $0 }.map { $0 + "/.venv/bin/python" }
        let candidates = [env["PROTOKE_PYTHON"]].compactMap { $0 } +
            virtualEnvironments + search.map { $0 + "/python3" }
        guard let python = candidates.first(where: { files.isExecutableFile(atPath: $0) }) else {
            throw StudioAPI.Failure.request("Python 3.10 or later is required. Run setup.sh from the Protoke folder.")
        }

        let folder = files.temporaryDirectory.appendingPathComponent("Protoke-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        directory = folder
        let ready = folder.appendingPathComponent("ready.json")
        let log = folder.appendingPathComponent("service.log")
        files.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }

        let process = Process()
        let lifetime = Pipe()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-B", "-u", backend + "/app.py", "--native-service", ready.path]
        process.currentDirectoryURL = URL(fileURLWithPath: backend, isDirectory: true)
        process.environment = env.merging(["PATH": search.joined(separator: ":")]) { _, new in new }
        process.standardInput = lifetime
        process.standardOutput = output
        process.standardError = output
        self.process = process
        self.lifetime = lifetime

        do {
            try process.run()
            for _ in 0..<200 {
                if let data = try? Data(contentsOf: ready) {
                    return try JSONDecoder().decode(StudioAPI.self, from: data)
                }
                if !process.isRunning { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let tail = String(((try? String(contentsOf: log, encoding: .utf8)) ?? "").suffix(600))
            throw StudioAPI.Failure.request(tail.isEmpty ? "The render service did not start in time." : tail)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        try? lifetime?.fileHandleForWriting.close()
        lifetime = nil
        process = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }
}
