import Foundation

/// What the studio can be asked to do: every route of the service contract,
/// by name. A path the enum does not know is a mistake in the client.
public enum StudioOperation: String, CaseIterable, Sendable {
    // The window, Settings and Support.
    case defaults, facePresets, faceSave, faceDelete, facePreview, statistics, savePreset
    case analysisCapabilities, renderCapabilities, componentStatus, componentSetup, componentCheck, componentStop, componentRemove
    case acousticCache, diagnostics, diagnosticsSave, diagnosticsRecover, diagnosticsEvent, diagnosticsFixture
    case implementations
    // Songs.
    case assets, expand, prepare, lookClip, jobStatus, track, cancel, retryPrepare, discard, render, clip, preview
    case word, wordFocus, look, director, artwork, presentation, pilotPresentation, timingSource, projectSave
    case automation

    private static let fixed: [String: StudioOperation] = [
        "api/defaults": .defaults, "api/face/presets": .facePresets, "api/face/save": .faceSave, "api/face/delete": .faceDelete,
        "api/face/preview": .facePreview, "api/stats": .statistics, "api/stats/preset": .savePreset,
        "api/analysis-capabilities": .analysisCapabilities, "api/render-capabilities": .renderCapabilities,
        "api/diagnostics": .diagnostics, "api/diagnostics/save": .diagnosticsSave, "api/diagnostics/recover": .diagnosticsRecover,
        "api/diagnostics/event": .diagnosticsEvent, "api/diagnostics/fixture": .diagnosticsFixture,
        "api/implementations": .implementations, "api/assets": .assets, "api/expand": .expand,
    ]
    private static let studio: [String: StudioOperation] = [
        "component-status": .componentStatus, "component-setup": .componentSetup, "component-check": .componentCheck,
        "component-stop": .componentStop, "component-remove": .componentRemove, "acoustic-cache": .acousticCache,
        "prepare": .prepare, "look-clip": .lookClip, "cancel": .cancel, "retry-prepare": .retryPrepare, "discard": .discard,
        "render": .render, "clip": .clip, "gpu-preview": .preview, "portable-preview": .preview, "word": .word,
        "word-focus": .wordFocus, "look": .look, "director": .director, "artwork": .artwork, "presentation": .presentation,
        "pilot-presentation": .pilotPresentation, "timing-source": .timingSource, "project-save": .projectSave,
    ]

    public init?(path: String) {
        let parts = path.split(separator: "/").map(String.init)
        if let known = Self.fixed[path] { self = known; return }
        guard parts.first == "api", parts.count >= 3 else { return nil }
        switch (parts[1], parts.count) {
        case ("status", 3): self = .jobStatus
        case ("studio", 5) where parts[4] == "track": self = .track
        case ("studio", 3) where parts[2].hasPrefix("automation"): self = .automation
        case ("studio", 3):
            guard let known = Self.studio[parts[2]] else { return nil }
            self = known
        default: return nil
        }
    }

    /// What a person was trying to do, for "… is not available without Python".
    public var title: String {
        switch self {
        case .prepare, .retryPrepare, .lookClip: "Preparing a song"
        case .render: "Exporting a video"
        case .clip, .preview: "The composition preview"
        case .word, .wordFocus, .presentation, .pilotPresentation, .timingSource: "Editing lyric timing"
        case .look, .director, .artwork, .automation: "Changing a prepared song’s look"
        case .projectSave: "Saving a portable project"
        case .componentSetup: "Setting up this component"
        case .componentCheck, .componentStop, .componentRemove, .componentStatus: "This component"
        case .diagnosticsFixture: "The built-in checks"
        default: "This action"
        }
    }
}

/// Which code did the work. Reported as it happened, never assumed.
public enum StudioImplementation: String, Codable, Sendable { case native, python }

/// An operation this mode or this computer does not have. A genuine failure is
/// a `StudioAPI.Failure` instead.
public struct StudioUnavailable: LocalizedError, Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Only a developer's Python service does this, and there is none.
        case notYetNative
        /// An optional part is not installed, in words for the person.
        case absent(String)
        /// The song at hand needs something this version does not have, for the reason given.
        case notYetNativeHere(String)
    }
    public let operation: StudioOperation
    public let reason: Reason

    public init(_ operation: StudioOperation, _ reason: Reason) {
        self.operation = operation
        self.reason = reason
    }

    public var errorDescription: String? {
        switch reason {
        case .notYetNative: "\(operation.title) is not possible in this version of Protoke."
        case .absent(let words), .notYetNativeHere(let words): words
        }
    }
}

/// Something that answers studio operations with the service's JSON.
public protocol StudioBackend: Sendable {
    var implementation: StudioImplementation { get }
    /// Whether this backend does `operation` itself, for this path and body.
    func handles(_ operation: StudioOperation, path: String, _ body: StudioSettings?) -> Bool
    func perform(_ operation: StudioOperation, path: String, _ body: StudioSettings?) async throws -> Data
    /// A prepared song's audio, artwork or clip, when this backend prepared it.
    func media(_ job: String, _ track: Int, _ kind: String) -> URL?
}

extension StudioBackend {
    public func media(_ job: String, _ track: Int, _ kind: String) -> URL? { nil }
}

/// The running Python service, seen by the native backend: what it must not
/// contradict while both exist.
public protocol StudioPeer: Sendable {
    /// The service's answer, or nil when it is not running. Never starts it.
    func askIfRunning(_ path: String, _ body: StudioSettings?) async throws -> Data?
    func state() async -> StudioPeerState
}

public enum StudioPeerState: Sendable {
    case notNeeded, starting, running
    /// It ran in this session and ended by itself.
    case stopped
}

/// A developer's Python service, started by the first operation that needs it
/// and not before. Everything the native backend answers leaves it untouched.
/// The app has none of its own.
public actor LegacyStudio: StudioBackend, StudioPeer {
    public nonisolated let implementation = StudioImplementation.python
    private let launch: @Sendable () async throws -> StudioService
    private var starting: Task<StudioService, any Error>?
    private let current = Running()

    /// `media` addresses are needed where nothing can wait.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var service: StudioService?
        var value: StudioService? {
            get { lock.withLock { service.flatMap { $0.isRunning ? $0 : nil } } }
            set { lock.withLock { service = newValue } }
        }
        var ended: Bool { lock.withLock { service.map { !$0.isRunning } ?? false } }
    }

    public init(launch: @escaping @Sendable () async throws -> StudioService) { self.launch = launch }

    public nonisolated func handles(_ operation: StudioOperation, path: String, _ body: StudioSettings?) -> Bool { true }

    public nonisolated var isRunning: Bool { current.value != nil }

    private func service() async throws -> StudioService {
        if let running = current.value { return running }
        if let starting { return try await starting.value }
        // Its own task: a caller that gives up must not end it for the others.
        let task = Task { try await launch() }
        starting = task
        defer { starting = nil }
        let service = try await task.value
        current.value = service
        return service
    }

    public func perform(_ operation: StudioOperation, path: String, _ body: StudioSettings?) async throws -> Data {
        // The queue lives in the service's memory, so a new one cannot continue it.
        if starting == nil, current.ended, operation != .prepare, Self.belongsToAQueue(path, body) {
            if operation == .discard { return Data("{}".utf8) }
            throw StudioAPI.Failure.request("The Python service stopped, and this queue with it. Start a new queue to prepare the songs again.")
        }
        return try await service().api.data(path, body)
    }

    private static func belongsToAQueue(_ path: String, _ body: StudioSettings?) -> Bool {
        if body?["jobId"]?.text != nil || path.hasPrefix("api/status/") { return true }
        let parts = path.split(separator: "/")          // api/studio/JOB/TRACK/KIND
        return parts.count >= 4 && Int(parts[3]) != nil
    }

    public func state() -> StudioPeerState {
        if starting != nil { return .starting }
        return current.value != nil ? .running : current.ended ? .stopped : .notNeeded
    }

    public func askIfRunning(_ path: String, _ body: StudioSettings?) async throws -> Data? {
        guard let running = current.value else { return nil }
        do { return try await running.api.data(path, body) } catch {
            // Gone meanwhile is the same as not running.
            guard running.isRunning else { return nil }
            throw error
        }
    }

    public nonisolated func media(_ job: String, _ track: Int, _ kind: String, version: String?) -> URL? {
        current.value?.api.media(job, track, kind, version: version)
    }

    /// Ends the service: it leaves when its input closes.
    public nonisolated func stop() { current.value = nil }
}

/// The studio as the window sees it. The native backend answers what it can.
/// The rest is reported as missing, unless a developer named a Python service.
public final class StudioClient: Sendable {
    public let native: any StudioBackend
    /// Nil in the app as it is shipped: there is then no way to start Python from here.
    public let legacy: LegacyStudio?
    private let ledger = Ledger()

    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [StudioOperation: StudioImplementation] = [:]
        func record(_ operation: StudioOperation, _ by: StudioImplementation) { lock.withLock { entries[operation] = by } }
        var all: [StudioOperation: StudioImplementation] { lock.withLock { entries } }
    }

    public init(native: any StudioBackend, legacy: LegacyStudio?) {
        self.native = native
        self.legacy = legacy
    }

    public var isNativeOnly: Bool { legacy == nil }

    /// Who last completed each operation in this session.
    public var performed: [StudioOperation: StudioImplementation] { ledger.all }

    /// Who would do this now, or nil when nobody can in this mode.
    public func implementation(of operation: StudioOperation, path: String = "", _ body: StudioSettings? = nil) -> StudioImplementation? {
        native.handles(operation, path: path, body) ? .native : legacy?.implementation
    }

    public func request<Response: Decodable>(
        _ path: String, _ body: StudioSettings? = nil, as: Response.Type = Response.self
    ) async throws -> Response {
        try JSONDecoder().decode(Response.self, from: await data(path, body))
    }

    public func data(_ path: String, _ body: StudioSettings? = nil) async throws -> Data {
        guard let operation = StudioOperation(path: path) else {
            throw StudioAPI.Failure.request("Protoke does not know the operation \(path).")
        }
        let backend: any StudioBackend
        if native.handles(operation, path: path, body) {
            backend = native
        } else if let legacy {
            backend = legacy
        } else {
            throw StudioUnavailable(operation, .notYetNative)
        }
        let answer = try await backend.perform(operation, path: path, body)
        ledger.record(operation, backend.implementation)
        return answer
    }

    /// Audio, artwork and clips of a prepared song, from whoever prepared it.
    public func media(_ job: String, _ track: Int, _ kind: String, version: String? = nil) -> URL? {
        native.media(job, track, kind) ?? legacy?.media(job, track, kind, version: version)
    }
}
