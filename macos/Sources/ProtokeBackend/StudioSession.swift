import Foundation
import ProtokeCore

/// Connects a window to the studio, which runs in the window's own process.
/// The Mac app and the GTK client both start here.
///
/// A developer can name a checkout in `PROTOKE_BACKEND`. Its Python service then
/// starts with the first operation the studio does not have. Protoke itself
/// does not look for Python.
public final class StudioSession: Sendable {
    public let client: StudioClient
    private let native: NativeBackend

    private init(_ client: StudioClient, _ native: NativeBackend) { (self.client, self.native) = (client, native) }

    /// - executables: the folder with Protoke's own tools.
    /// - resources: where the acknowledgements and the build's description are.
    public static func open(executables: URL?, resources: URL? = nil) async -> StudioSession {
        // Reads the support log folder, so it is kept off the window's thread.
        await Task.detached {
            let environment = StudioEnvironment(executables: executables)
            let legacy = environment.backend.map { backend in
                LegacyStudio {
                    guard let python = environment.python else { throw StudioAPI.Failure.request("The service in PROTOKE_BACKEND needs Python 3.10 or later.") }
                    return try await StudioService.launch(backend: backend, python: python.executable, environment: environment.variables)
                }
            }
            let native = NativeBackend(environment, resources: resources, peer: legacy)
            return StudioSession(StudioClient(native: native, legacy: legacy), native)
        }.value
    }

    /// The window has what it needs. A check that started this program reads here
    /// who did the work so far, and whether a Python service is running.
    public func opened() { Self.report(client) }

    /// Writes that report when a check asked for one.
    public static func report(_ client: StudioClient) {
        guard let path = ProcessInfo.processInfo.environment["PROTOKE_CI_OPENED"] else { return }
        let row = Report(nativeOnly: client.isNativeOnly, serviceRunning: client.legacy?.isRunning ?? false,
                         performed: Dictionary(uniqueKeysWithValues: client.performed.map { ($0.key.rawValue, $0.value.rawValue) }))
        try? JSONEncoder().encode(row).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private struct Report: Encodable {
        let nativeOnly: Bool, serviceRunning: Bool, performed: [String: String]
    }

    /// The window is closing: ends the service and marks this run as finished.
    public func close() {
        client.legacy?.stop()
        let done = DispatchSemaphore(value: 0), native = native
        Task.detached { await native.close(); done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }
}
