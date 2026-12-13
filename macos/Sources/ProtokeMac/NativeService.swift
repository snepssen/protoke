import Foundation
import ProtokeCore

@MainActor
final class NativeService {
    private var service: StudioService?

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
        let support = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/protoke/python/bin/python").path
        let virtualEnvironments = [development, backend].compactMap { $0 }.map { $0 + "/.venv/bin/python" } + [support]
        let candidates = [env["PROTOKE_PYTHON"]].compactMap { $0 } +
            virtualEnvironments + search.map { $0 + "/python3" }
        guard let python = candidates.first(where: { files.isExecutableFile(atPath: $0) }) else {
            throw StudioAPI.Failure.request("Python 3.10 or later is required. Run setup.sh from the Protoke folder.")
        }

        var environment = env.merging(["PATH": search.joined(separator: ":")]) { _, new in new }
        if let cli = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("protokealign"),
           files.isExecutableFile(atPath: cli.path) {
            environment["PROTOKE_PHONETIC_CLI"] = cli.path
        }
        if let cli = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("protokerender"),
           files.isExecutableFile(atPath: cli.path) {
            environment["PROTOKE_RENDER_CLI"] = cli.path
        }
        if let cli = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("protoke-render"),
           files.isExecutableFile(atPath: cli.path) {
            environment["PROTOKE_PORTABLE_RENDER"] = cli.path
        }
        let service = try await StudioService.launch(
            backend: URL(fileURLWithPath: backend, isDirectory: true),
            python: URL(fileURLWithPath: python),
            environment: environment
        )
        self.service = service
        return service.api
    }

    func stop() { service = nil }
}
