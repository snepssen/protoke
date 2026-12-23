import CPlatform
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One attempt to bring a partial file to its full size. Every byte goes
/// straight to the file, so an attempt that ends early is never lost.
final class ModelTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Problem: Error {
        /// Trying again will not help.
        case refused(String)
        /// What is on disk cannot be continued.
        case startOver
        case interrupted(String)

        var message: String {
            switch self {
            case .refused(let text), .interrupted(let text): text
            case .startOver: "The server would not continue the download."
            }
        }
    }

    private let file: URL
    private let size: Int64
    private let progress: @Sendable (Int64) -> Void
    // Everything below is used on the session's serial queue, apart from the
    // outcome, which the lock guards.
    private var handle: FileHandle?
    /// An answer that begins again and does not say how long it is. It takes
    /// the partial file's place only once it holds more, so a wrong answer
    /// cannot cost what had arrived.
    private var replacing = false
    private var kept: Int64 = 0
    private var hasLength = false
    private var written: Int64 = 0
    private var offset: Int64 = 0
    private var problem: Problem?
    private let lock = NSLock()
    private var outcome: Result<Void, Error>?
    private var waiting: CheckedContinuation<Void, Error>?

    init(to file: URL, size: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.size = size
        self.progress = progress
    }

    static func replacement(_ file: URL) -> URL { file.appendingPathExtension("whole") }

    /// What an attempt that was killed left in `replacement`: used if it is
    /// the longer one, deleted otherwise.
    static func recover(_ file: URL, size: Int64) throws {
        let other = replacement(file)
        guard let found = FileStamp(other), !FileStamp.isLink(other) else {
            if FileStamp.isLink(other) { try FileManager.default.removeItem(at: other) }
            return
        }
        if found.size <= size, found.size > FileStamp(file)?.size ?? 0 { try ExactFiles.move(other.path, file.path) } else { try FileManager.default.removeItem(at: other) }
    }

    /// Never through a link: the file it names is not Protoke's.
    private static func open(_ url: URL, empty: Bool = false) throws -> FileHandle {
        #if os(Windows)
        if FileStamp.isLink(url) { throw Problem.refused("It is a link.") }
        let code = protoke_create(url.path, empty ? 0 : 1, 0o644)
        guard code == 0 || code == EEXIST else { throw Problem.refused(ExactFiles.reason(code)) }
        guard let handle = FileHandle(forUpdatingAtPath: url.path) else { throw Problem.refused(ExactFiles.reason(EACCES)) }
        return handle
        #else
        let descriptor = Foundation.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | (empty ? O_TRUNC : 0), 0o644)
        guard descriptor >= 0 else { throw Problem.refused(ExactFiles.reason(errno)) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        #endif
    }

    /// Checksums decide what is installed; https keeps others from seeing or
    /// holding up the request. A plain address is for this computer only.
    static func isAcceptable(_ url: URL) -> Bool {
        url.scheme == "https" || url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
    }

    func run(_ source: URL) async throws {
        let handle = try Self.open(file)
        do { offset = Int64(try handle.seekToEnd()) } catch { throw Problem.refused(error.localizedDescription) }
        self.handle = handle
        written = offset
        var request = URLRequest(url: source)
        // A compressed answer would not have the pinned size.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        // No cookies, no cache: gigabytes must not land in the app's URL cache.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 60
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer {
            session.finishTasksAndInvalidate()
            try? handle.close()
            if replacing {
                try? self.handle?.close()
                if written > kept { _ = protoke_rename(Self.replacement(file).path, file.path) } else { _ = protoke_remove(Self.replacement(file).path) }
            }
        }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                waiting = continuation
                let early = outcome
                if early != nil { waiting = nil }
                lock.unlock()
                if let early { continuation.resume(with: early) } else { task.resume() }
            }
        } onCancel: { task.cancel() }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let continuation = waiting
        waiting = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, Self.isAcceptable(url) else {
            problem = .refused("The server sent an address that is not secure.")
            return completionHandler(nil)
        }
        var next = request
        next.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { next.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        problem = problem ?? judge(response as? HTTPURLResponse)
        completionHandler(problem == nil ? .allow : .cancel)
    }

    private func judge(_ response: HTTPURLResponse?) -> Problem? {
        switch response?.statusCode ?? 0 {
        case 200:
            // The whole file, whatever was asked for. A page from a proxy or a
            // server under repair must not become a part of it, or replace one.
            let length = response?.expectedContentLength ?? -1
            hasLength = length >= 0
            guard length < 0 ? response?.mimeType != "text/html" : length == size else {
                return .interrupted("The model server sent something other than the pinned file.")
            }
            guard offset > 0 else { return nil }
            do {
                if hasLength {
                    // The right length: begin again in place, which needs no room for a second copy.
                    try handle?.truncate(atOffset: 0)
                    (offset, written) = (0, 0)
                    return nil
                }
                handle = try Self.open(Self.replacement(file), empty: true)
                (replacing, kept, offset, written) = (true, offset, 0, 0)
                return nil
            } catch { return error as? Problem ?? .refused(error.localizedDescription) }
        case 206:
            return response?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(offset)-") == true ? nil : .startOver
        case 416: return .startOver
        case 408, 425, 429, 500...599: return .interrupted("The model server is busy (\(response!.statusCode)).")
        case let code: return .refused("The model server answered \(code).")
        }
    }

    private func discard() {
        try? handle?.truncate(atOffset: 0)
        written = 0
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil else { return }
        guard written + Int64(data.count) <= size else {
            // Not the pinned file. Nothing of it may be continued later.
            discard()
            problem = .refused("The server sent more than the pinned file holds.")
            return dataTask.cancel()
        }
        do {
            try handle?.write(contentsOf: data)
            written += Int64(data.count)
            progress(written)
        } catch {
            problem = .refused(error.localizedDescription)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let problem { return finish(.failure(problem)) }
        if (error as? URLError)?.code == .cancelled { return finish(.failure(CancellationError())) }
        if let error { return finish(.failure(Problem.interrupted(error.localizedDescription))) }
        // It ended without an error and without naming a length: that was all, so it is not the file.
        if written < size, !hasLength, offset == 0 { discard() }
        finish(written == size ? .success(()) : .failure(Problem.interrupted("The connection closed early.")))
    }
}
