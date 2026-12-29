import CPlatform
import Foundation

// Adapted from ModelStore in speech-core (MIT), which checks sizes. This one
// also checks SHA-256, continues an interrupted download, and uses the copies
// already in the Hugging Face cache.

/// The pinned models on this computer.
///
/// Only `root` is ever written: `<root>/<id>/<revision>/<file>`, the folders
/// Protoke has always used. A copy in an override folder or the Hugging Face
/// cache is used where it is, and never changed or removed, because other
/// programs may share it. A link inside `root` counts the same way: a repair
/// replaces the link, not the file it names.
public struct ModelStore: Sendable {
    public struct Failure: LocalizedError, Sendable, Equatable {
        public let errorDescription: String?
        public init(_ message: String) { errorDescription = message }
    }

    public enum State: String, Sendable {
        /// Every file is there at its size, and none is known to be damaged.
        case ready
        /// A file is there, but it is not the pinned one.
        case damaged
        /// Missing, or only partly installed.
        case absent
    }

    public struct Status: Sendable {
        public let model: PinnedModel
        public let state: State
        /// The folder in use, or where an installation would go.
        public let folder: URL
        /// Every file's checksum was confirmed since it was last written.
        public let verified: Bool
        /// Protoke's own copy is damaged, even if another one is in use.
        public let ownDamaged: Bool
        /// Bytes `remove` would free.
        public let removable: Int64
        /// Bytes of an unfinished download, which the next one continues.
        public let partial: Int64
    }

    public let root: URL
    public let environment: [String: String]

    public init(root: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.root = root ?? Locations.cache(environment: environment).appendingPathComponent("models")
        self.environment = environment
    }

    // MARK: Where models are

    /// Protoke's own copy.
    public func own(_ model: PinnedModel) -> URL {
        root.appendingPathComponent(model.id).appendingPathComponent(model.revision)
    }

    /// The shared cache, by the rules of Hugging Face's own library.
    static func hub(_ environment: [String: String]) -> URL {
        func path(_ key: String) -> URL? {
            environment[key].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        }
        if let hub = path("HF_HUB_CACHE") ?? path("HUGGINGFACE_HUB_CACHE") { return hub }
        let caches = path("XDG_CACHE_HOME") ?? Locations.home(environment).appendingPathComponent(".cache")
        return (path("HF_HOME") ?? caches.appendingPathComponent("huggingface")).appendingPathComponent("hub")
    }

    /// Where a copy is looked for, in the order the Python code uses.
    public func folders(_ model: PinnedModel) -> [URL] {
        let named = model.override.flatMap { environment[$0] }.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let shared = Self.hub(environment)
            .appendingPathComponent("models--" + model.repository.replacingOccurrences(of: "/", with: "--"))
            .appendingPathComponent("snapshots").appendingPathComponent(model.revision)
        return [named, own(model), model.isShared ? root : nil, shared].compactMap { $0 }
    }

    /// Reads sizes and earlier checks only, so it is quick on any model.
    public func status(_ model: PinnedModel) -> Status { status(model, Checked(root: root).load()) }

    private func status(_ model: PinnedModel, _ known: [FileStamp: String]) -> Status {
        func isDamaged(_ file: PinnedModel.File, _ stamp: FileStamp?) -> Bool {
            stamp.map { $0.size != file.size || (known[$0] ?? file.sha256) != file.sha256 } ?? false
        }
        let ownDamaged = model.files.contains { file in
            let url = own(model).appendingPathComponent(file.name)
            return !mine([url], model).isEmpty && isDamaged(file, FileStamp(url))
        }
        var damaged = false
        for folder in folders(model) {
            // A file that cannot be read is as good as missing.
            let found = model.files.map { file in
                let url = folder.appendingPathComponent(file.name)
                return protoke_can_read(url.path) != 0 ? FileStamp(url) : nil
            }
            guard found.contains(where: { $0 != nil }) else { continue }
            let digests = found.map { $0.flatMap { known[$0] } }
            if zip(model.files, zip(found, digests)).allSatisfy({ $1.0?.size == $0.size && ($1.1 ?? $0.sha256) == $0.sha256 }) {
                return Status(model: model, state: .ready, folder: folder, verified: digests.allSatisfy { $0 != nil }, ownDamaged: ownDamaged,
                              removable: removable(model), partial: partial(model))
            }
            damaged = damaged || zip(model.files, found).contains(where: isDamaged)
        }
        return Status(model: model, state: damaged ? .damaged : .absent, folder: own(model), verified: false, ownDamaged: ownDamaged,
                      removable: removable(model), partial: partial(model))
    }

    /// Reads whole files and compares checksums. With `again`, also those
    /// that were already checked and look unchanged.
    public func verify(_ model: PinnedModel, again: Bool = false) throws -> Status {
        // What was read now counts, even if it cannot be recorded.
        var known = Checked(root: root).load()
        for folder in folders(model) where try isWhole(folder, model, again: again, &known) { break }
        return status(model, known)
    }

    private func isWhole(_ folder: URL, _ model: PinnedModel, again: Bool, _ known: inout [FileStamp: String]) throws -> Bool {
        var whole = true
        for file in model.files { whole = try matches(folder.appendingPathComponent(file.name), file, again: again, &known) && whole }
        return whole
    }

    private func matches(_ url: URL, _ file: PinnedModel.File, again: Bool, _ known: inout [FileStamp: String]) throws -> Bool {
        try Task.checkCancellation()
        guard let stamp = FileStamp(url), stamp.size == file.size else { return false }
        if !again, let digest = known[stamp] { return digest == file.sha256 }
        // Unreadable, or changed while it was read: not usable, and nothing is recorded.
        guard let digest = try? FileIdentity.sha256(of: url), FileStamp(url) == stamp else { return false }
        known[stamp] = digest
        Checked(root: root).record(stamp, digest)
        return digest == file.sha256
    }

    // MARK: Installing and removing

    /// Fetch what is missing or damaged. `progress` gets the bytes of the
    /// whole model that are in place. Cancelling, or losing the connection,
    /// keeps what arrived; the next call continues from there. A file is only
    /// put in its place once its checksum matches.
    @discardableResult
    public func install(_ model: PinnedModel, retries: Int = 4, pause: Duration = .seconds(1),
                        progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> Status {
        // Asked for by hand, so earlier checks are not taken on trust.
        var known = Checked(root: root).load()
        for folder in folders(model) where try isWhole(folder, model, again: true, &known) { return status(model, known) }
        let folder = own(model)
        guard linkedFolders(model).isEmpty else {
            throw Failure("A folder Protoke keeps the \(model.title) in is a link, and its files are not the pinned ones. Nothing was changed. Remove the link, or put the right files there.")
        }
        let lock = try StoreLock(root: root, model: model)
        defer { lock.release() }

        var missing: [PinnedModel.File] = []
        for file in model.files where try !matches(folder.appendingPathComponent(file.name), file, again: false, &known) { missing.append(file) }
        // Another copy of Protoke may have finished it meanwhile.
        if missing.isEmpty { return status(model, known) }
        guard !isOffline else { throw Failure("The \(model.title) is not installed, and HF_HUB_OFFLINE forbids downloading it.") }
        let parts = folder.appendingPathComponent(".partial")
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        for part in self.parts(model) where FileStamp.isLink(part) { try FileManager.default.removeItem(at: part) }
        for file in model.files { try ModelTransfer.recover(parts.appendingPathComponent(file.sha256), size: file.size) }
        var done = model.bytes - missing.reduce(0) { $0 + $1.size }
        let arrived = missing.reduce(0) { $0 + min($1.size, FileStamp(parts.appendingPathComponent($1.sha256))?.size ?? 0) }
        try requireSpace(model.bytes - done - arrived, model)

        for file in missing {
            let part = parts.appendingPathComponent(file.sha256), base = done
            let source = try address(model, file)
            var again = true
            while true {
                let joined = try await fetch(source, to: part, size: file.size, model: model, retries: retries, pause: pause) { progress(base + $0) }
                try Task.checkCancellation()
                if try FileIdentity.sha256(of: part) == file.sha256 { break }
                try FileManager.default.removeItem(at: part)
                // Joined from several answers, one of which may have been wrong.
                guard joined, again else { throw Failure("The downloaded \(model.title) did not match its pinned checksum (\(file.name)). Nothing was installed. Try again later.") }
                again = false
            }
            let target = folder.appendingPathComponent(file.name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Replaces a damaged file or a link in one step, never through it.
            let moved = protoke_rename(part.path, target.path)
            guard moved == 0 else { throw Failure("The \(model.title) could not be put in place: \(ExactFiles.reason(moved)).") }
            if let stamp = FileStamp(target) {
                known[stamp] = file.sha256
                Checked(root: root).record(stamp, file.sha256)
            }
            done += file.size
            progress(done)
        }
        try? FileManager.default.removeItem(at: parts)
        return status(model, known)
    }

    /// Delete Protoke's own files of this model and what a stopped download
    /// left. Links, unknown files and shared copies stay.
    @discardableResult
    public func remove(_ model: PinnedModel) throws -> Status {
        let folder = own(model)
        guard !ownFiles(model).isEmpty || FileStamp.isFolder(folder) else { return status(model) }
        let lock = try StoreLock(root: root, model: model)
        defer { lock.release() }
        for url in ownFiles(model) { try FileManager.default.removeItem(at: url) }
        // Folders this leaves empty.
        var folders = [folder.appendingPathComponent(".partial")]
        folders += model.files.map { folder.appendingPathComponent($0.name).deletingLastPathComponent() }.filter { $0.path != folder.path }
        for place in folders + [folder, folder.deletingLastPathComponent()] { rmdir(place.path) }
        return status(model)
    }

    /// Every folder between `root` and a file of this model that is a link.
    /// What is behind one belongs to someone else.
    private func linkedFolders(_ model: PinnedModel) -> [URL] {
        let folder = own(model)
        var places = Set([folder.deletingLastPathComponent(), folder])
        for file in model.files.map({ folder.appendingPathComponent($0.name) }) + parts(model) {
            var place = file.deletingLastPathComponent()
            while place.path.count > folder.path.count {
                places.insert(place)
                place.deleteLastPathComponent()
            }
        }
        return places.filter(FileStamp.isLink)
    }

    private func ownFiles(_ model: PinnedModel) -> [URL] { mine(model.files.map { own(model).appendingPathComponent($0.name) } + parts(model) + parts(model).map(ModelTransfer.replacement), model) }

    private func mine(_ files: [URL], _ model: PinnedModel) -> [URL] {
        let linked = linkedFolders(model).map { $0.path + "/" }
        return files.filter { file in !FileStamp.isLink(file) && FileStamp(file) != nil && !linked.contains { file.path.hasPrefix($0) } }
    }

    private func parts(_ model: PinnedModel) -> [URL] {
        model.files.map { own(model).appendingPathComponent(".partial").appendingPathComponent($0.sha256) }
    }

    private func removable(_ model: PinnedModel) -> Int64 { ownFiles(model).reduce(0) { $0 + (FileStamp($1)?.size ?? 0) } }
    private func partial(_ model: PinnedModel) -> Int64 { parts(model).reduce(0) { sum, part in
        sum + (mine([part, ModelTransfer.replacement(part)], model).compactMap { FileStamp($0)?.size }.max() ?? 0)
    } }

    private func requireSpace(_ needed: Int64, _ model: PinnedModel) throws {
        guard needed > 0,
              let free = (try? FileManager.default.attributesOfFileSystem(forPath: root.path))?[.systemFreeSize] as? NSNumber else { return }
        var available = free.int64Value
        #if os(macOS)
        // Counts what macOS clears by itself when space is needed.
        if let important = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            available = max(available, important)
        }
        #endif
        // Room for the system to keep working, but no more than the download itself.
        let wanted = needed + min(needed, 500_000_000)
        guard available >= wanted else {
            throw Failure("Installing the \(model.title) takes \(Self.size(wanted)) of free space, and only \(Self.size(available)) is free. Make room and try again.")
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(max(1, bytes / 1_000_000)) MB"
    }

    private var isOffline: Bool {
        ["1", "ON", "YES", "TRUE"].contains((environment["HF_HUB_OFFLINE"].flatMap { $0.isEmpty ? nil : $0 } ?? environment["TRANSFORMERS_OFFLINE"] ?? "").uppercased())
    }

    private func source(_ model: PinnedModel) -> URL? { model.staging.flatMap { environment[$0] }.flatMap { $0.isEmpty ? nil : URL(string: $0) } }

    /// Whether there is an address to download it from.
    public func isOffered(_ model: PinnedModel) -> Bool { model.staging == nil || model.address != nil || source(model) != nil }

    /// `HF_ENDPOINT` names a mirror, as it does for Hugging Face's own tools.
    public func address(_ model: PinnedModel, _ file: PinnedModel.File) throws -> URL {
        if let staging = model.staging, let source = source(model) {
            guard ModelTransfer.isAcceptable(source) else { throw Failure("\(staging) must be an https address.") }
            return source.appendingPathComponent(file.name)
        }
        guard isOffered(model) else { throw Failure("The \(model.title) is not published yet, so it cannot be downloaded.") }
        if let address = model.address, let url = URL(string: address) { return url.appendingPathComponent(file.name) }
        let named = environment["HF_ENDPOINT"].flatMap { $0.isEmpty ? nil : $0 } ?? "https://huggingface.co"
        guard var url = URL(string: named), ModelTransfer.isAcceptable(url) else {
            throw Failure("HF_ENDPOINT must be an https address.")
        }
        for part in [model.repository, "resolve", file.source ?? model.revision, file.name] { url.appendPathComponent(part) }
        return url
    }

    /// Whether the file was put together from more than one answer.
    private func fetch(_ source: URL, to part: URL, size: Int64, model: PinnedModel, retries: Int, pause: Duration,
                       progress: @escaping @Sendable (Int64) -> Void) async throws -> Bool {
        var failures = 0, wait = pause, most = FileStamp(part)?.size ?? 0
        while true {
            let before = FileStamp(part)?.size ?? 0
            if before == size { progress(size); return true }
            if before > size { try FileManager.default.removeItem(at: part) }
            do {
                try await ModelTransfer(to: part, size: size, progress: progress).run(source)
                return before > 0
            } catch let problem as ModelTransfer.Problem {
                try Task.checkCancellation()
                switch problem {
                case .refused(let message): throw Failure("The \(model.title) could not be downloaded: \(message)")
                case .startOver: try? FileManager.default.removeItem(at: part)
                case .interrupted: break
                }
                // Tries that get further than any before do not count against it.
                let now = FileStamp(part)?.size ?? 0
                if now > most { (most, failures, wait) = (now, 0, pause) }
                failures += 1
                guard failures <= retries else {
                    throw Failure("The \(model.title) could not be downloaded: \(problem.message) What arrived is kept, and the next try continues from there.")
                }
                try await Task.sleep(for: wait)
                wait *= 2
            }
        }
    }
}

/// A file as it is now. The same path, size and time is taken as unchanged.
package struct FileStamp: Hashable {
    let path: String
    package let size: Int64
    package let modified: Int64

    /// Follows links to the file itself.
    package init?(_ url: URL) {
        guard let info = Self.look(url, follow: true), info.kind == 1 else { return nil }
        path = ProjectManifest.realPath(url.path)
        size = info.size
        modified = info.modified
    }

    private static func look(_ url: URL, follow: Bool) -> ProtokeFile? {
        var info = ProtokeFile()
        return protoke_file(url.path, follow ? 1 : 0, &info) == 0 ? info : nil
    }

    static func isLink(_ url: URL) -> Bool { look(url, follow: false)?.kind == 3 }

    /// A folder itself, not a link to one.
    static func isFolder(_ url: URL) -> Bool { look(url, follow: false)?.kind == 2 }
}

/// Checksums already computed, so gigabytes are not read again at each start.
/// Losing this file only costs time.
private struct Checked {
    let root: URL
    var url: URL { root.appendingPathComponent("checked.json") }

    func load() -> [FileStamp: String] {
        guard let data = try? Data(contentsOf: url), let rows = (try? JSONDecoder().decode([Row].self, from: data)) else { return [:] }
        return Dictionary(rows.map { (FileStamp(path: $0.path, size: $0.size, modified: $0.modified), $0.sha256) }, uniquingKeysWith: { _, last in last })
    }

    func record(_ stamp: FileStamp, _ digest: String) {
        // One writer at a time, or one of two entries would be lost.
        let folder = root.appendingPathComponent(".locks")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let turn = protoke_lock(folder.appendingPathComponent("checked").path, 1, 1)
        defer { protoke_unlock(turn) }
        // One entry per path, and none for files that are gone.
        var known = load().filter { $0.key.path != stamp.path && FileManager.default.fileExists(atPath: $0.key.path) }
        known[stamp] = digest
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let rows = known.map { Row(path: $0.key.path, size: $0.key.size, modified: $0.key.modified, sha256: $0.value) }.sorted { $0.path < $1.path }
        if let data = try? encoder.encode(rows) { try? data.write(to: url, options: .atomic) }
    }

    private struct Row: Codable { let path: String, size: Int64, modified: Int64, sha256: String }
}

extension FileStamp {
    init(path: String, size: Int64, modified: Int64) {
        self.path = path
        self.size = size
        self.modified = modified
    }
}

/// One process at a time changes a model. The system drops the lock when its
/// holder ends, however it ends.
private struct StoreLock {
    private let lock: Int

    init(root: URL, model: PinnedModel) throws {
        let folder = root.appendingPathComponent(".locks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock = protoke_lock(folder.appendingPathComponent(model.id).path, 0, 1)
        if lock == -1 { throw ModelStore.Failure("Another copy of Protoke is already working on the \(model.title).") }
        guard lock >= 0 else { throw ModelStore.Failure("Protoke cannot write to its models folder.") }
    }

    func release() { protoke_unlock(lock) }
}
