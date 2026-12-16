import CGtk
import Foundation
import Glibc
import ProtokeCore

struct PreviewFrame: Sendable {
    let width: Int
    let height: Int
    let pixels: Data
    let milliseconds: Double
}

final class PreviewRenderer: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffered = Data()
    private let queue = DispatchQueue(label: "protoke.preview")
    private let lock = NSLock()

    init(binary: String, recipe: String) throws {
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [recipe, "--preview-session"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    deinit { close() }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if process.isRunning { process.terminate() }
    }

    private func transact(_ message: StudioSettings) throws -> StudioSettings {
        var bytes = try JSONEncoder().encode(message)
        bytes.append(10)
        try input.fileHandleForWriting.write(contentsOf: bytes)
        while true {
            if let last = buffered.firstIndex(of: 10), last - buffered.startIndex < 4096 {
                let header = buffered.prefix(upTo: last)
                buffered.removeSubrange(...last)
                return try JSONDecoder().decode(StudioSettings.self, from: header)
            }
            if buffered.count >= 4096 { break }
            try read()
        }
        throw StudioAPI.Failure.request("The preview header was invalid.")
    }

    private func read() throws {
        // A pipe read must return the available bytes, including the final
        // short block of a frame while the child awaits the next command.
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let descriptor = output.fileHandleForReading.fileDescriptor
        var count: Int
        repeat {
            count = chunk.withUnsafeMutableBytes { Glibc.read(descriptor, $0.baseAddress, $0.count) }
        } while count < 0 && errno == EINTR
        guard count > 0 else { throw StudioAPI.Failure.request("The preview renderer stopped.") }
        buffered.append(contentsOf: chunk.prefix(count))
    }

    func render(id: Int, time: Int, width: Int, height: Int, intensity: Double, patch: JSONValue?,
                complete: @escaping (Result<PreviewFrame, Error>) -> Void) {
        queue.async { [self] in
            let result = Result {
                if let patch {
                    let reply = try transact(["op": .string("patch"), "id": .number(Double(id)), "patch": patch])
                    guard reply["patched"]?.flag == true else {
                        throw StudioAPI.Failure.request("The renderer declined the modulation update.")
                    }
                }
                let header = try transact(["op": .string("frame"), "id": .number(Double(id)),
                                          "size": .array([.number(Double(width)), .number(Double(height))]),
                                          "time": .number(Double(time)), "intensity": .number(intensity)])
                let count = width * height * 4
                guard header["id"]?.number == Double(id), header["width"]?.number == Double(width),
                      header["height"]?.number == Double(height), header["bytes"]?.number == Double(count) else {
                    throw StudioAPI.Failure.request("The renderer returned an unexpected preview frame.")
                }
                while buffered.count < count { try read() }
                let pixels = Data(buffered.prefix(count))
                buffered.removeFirst(count)
                return PreviewFrame(width: width, height: height, pixels: pixels,
                                    milliseconds: header["renderMilliseconds"]?.number ?? 0)
            }
            onGTK { complete(result) }
        }
    }
}

extension LinuxStudio {
    func withoutPlaybackReset<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T,
                                           next: @escaping (T) -> Void) {
        Task.detached { [weak self] in
            let result: Result<T, Error>
            do { result = .success(try await operation()) }
            catch { result = .failure(error) }
            onGTK {
                switch result {
                case .success(let value): next(value)
                case .failure(let error): self?.showError(error.localizedDescription)
                }
            }
        }
    }

    func toggleLivePreview() {
        if liveRenderer != nil {
            closeLivePreview()
            timeline?.updateLiveControls()
            return
        }
        guard let api, let jobID, duration > 0, !liveOpening else { return }
        let index = trackIndex
        let request: StudioSettings = ["jobId": .string(jobID), "track": .number(Double(index)),
            "position": .number(cursor), "renderer": settings["renderer"] ?? .string("automatic")]
        liveOpening = true
        withoutPlaybackReset({
            try? await api.request("api/studio/portable-preview", request, as: StudioSettings.self)
        }) { [weak self] result in
            guard let self else { return }
            liveOpening = false
            guard stage == .sync, trackIndex == index else { return }
            guard let result else { showError("Live Preview could not be prepared. Use Render Preview for a proof."); return }
            if let fallback = result["fallback"]?.text { showError(fallback); return }
            guard let binary = result["executable"]?.text, let recipe = result["recipe"]?.text,
                  let width = result["width"]?.number, let height = result["height"]?.number else { return }
            do {
                liveRenderer = try PreviewRenderer(binary: binary, recipe: recipe)
                liveAspect = width / height
                liveIntensity = result["intensity"]?.number ?? 1
                liveSoftware = result["software"]?.flag == true
                liveSequence = 0
                liveDropped = 0
                timeline?.updateLiveControls()
                requestLiveFrame(supersede: true)
            } catch { showError(error.localizedDescription) }
        }
    }

    func requestLiveFrame(supersede: Bool = false) {
        guard let renderer = liveRenderer, duration > 0 else { return }
        if supersede { liveRevision += 1 }
        if livePending { liveDropped += 1; return }
        livePending = true
        liveSequence += 1
        let revision = liveRevision
        let patch = livePatch
        livePatch = nil
        let requestedWidth = min(960, max(320, timeline?.previewWidth ?? 640))
        let height = min(720, max(1, Int((Double(requestedWidth) / liveAspect).rounded())))
        let width = min(requestedWidth, max(1, Int(Double(height) * liveAspect)))
        let time = min(max(0, Int((cursor * 1_000_000).rounded())),
                       max(0, Int((duration * 1_000_000).rounded()) - 1))
        renderer.render(id: liveSequence, time: time, width: width, height: height,
                        intensity: liveIntensity, patch: patch) { [weak self, weak renderer] result in
            guard let self else { return }
            livePending = false
            guard liveRenderer === renderer, liveRenderer != nil else {
                if liveRenderer != nil { requestLiveFrame() }
                return
            }
            switch result {
            case .success(let frame):
                if revision != liveRevision {
                    requestLiveFrame()
                } else {
                    liveFrame = frame
                    timeline?.presentPreview(frame, dropped: liveDropped)
                }
            case .failure:
                closeLivePreview()
                timeline?.updateLiveControls()
                showError("Live Preview stopped (PREVIEW.RENDER_FAILED). Reopen it to retry or use Render Preview.")
                if let api {
                    Task.detached {
                        let _: StudioSettings? = try? await api.request("api/diagnostics/event",
                            ["code": .string("PREVIEW.RENDER_FAILED")])
                    }
                }
            }
        }
    }

    func closeLivePreview() {
        liveRenderer?.close()
        liveRenderer = nil
        liveFrame = nil
        livePatch = nil
        liveRevision += 1
    }
}
