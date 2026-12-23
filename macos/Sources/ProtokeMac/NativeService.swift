import Foundation
import ProtokeBackend
import ProtokeCore

/// The app's one session with the studio.
@MainActor
final class NativeService {
    private var session: StudioSession?

    func start() async -> StudioClient {
        let session = await StudioSession.open(executables: Bundle.main.executableURL?.deletingLastPathComponent(), resources: Bundle.main.resourceURL)
        self.session = session
        return session.client
    }

    func opened() { session?.opened() }
    func stop() { session?.close() }
}
