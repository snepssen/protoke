import Foundation
import ProtokeBackend
import ProtokeCore
import ProtokeProject

/// A whole session over standard input and output, for a window in another language.
///
/// Each line asks one thing: `{"path", "body"}`, or `{"media": [JOB, TRACK, KIND]}` for a file's place.
/// A path under `window/` is for what a Swift window does itself; see `WindowRequests`.
/// The answer is `{"code", "answer"}`; code 3 means not available here, 1 that it failed.
/// A request with an `id` is answered with it, beside others. Without one, requests take turns.
struct Server: Sendable {
    let client: StudioClient
    private let output = Output()
    private let window = WindowRequests()

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        func write(_ value: OrderedJSON) { lock.withLock { FileHandle.standardOutput.write(value.serialized() + Data("\n".utf8)) } }
    }

    init(_ client: StudioClient) { self.client = client }

    func run(close: @Sendable @escaping () async -> Void) async {
        let lines = AsyncStream<String> { stream in
            Thread.detachNewThread {
                while let line = readLine() { stream.yield(line) }
                stream.finish()
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for await line in lines {
                guard let asked = try? OrderedJSON.parse(Data(line.utf8)) else {
                    output.write(Self.failure(1, "This request is not valid JSON."))
                    continue
                }
                if let id = asked["id"] {
                    group.addTask { output.write(.object([("id", id)] + (await answer(asked).fields ?? []))) }
                } else {
                    output.write(await answer(asked))
                }
            }
            // The window has closed: what still runs is stopped, and its files are removed.
            group.cancelAll()
            await close()
        }
    }

    private static func failure(_ code: Int, _ message: String) -> OrderedJSON {
        .object([("code", .integer(code)), ("answer", .object([("error", .string(message))]))])
    }

    private func answer(_ asked: OrderedJSON) async -> OrderedJSON {
        do {
            let answer: OrderedJSON
            if let media = asked["media"]?.items, media.count == 3 {
                answer = client.media(media[0].text ?? "", Int(media[1].double ?? -1), media[2].text ?? "").map { .string($0.path) } ?? .null
            } else {
                let body = try asked["body"].flatMap { $0.fields == nil ? nil : $0 }.map { try JSONDecoder().decode(StudioSettings.self, from: $0.serialized()) }
                let path = asked["path"]?.text ?? ""
                answer = path.hasPrefix("window/") ? try await window.answer(String(path.dropFirst(7)), body ?? [:], client: client)
                    : try OrderedJSON.parse(await client.data(path, body))
            }
            return .object([("code", .integer(0)), ("answer", answer)])
        } catch {
            return Self.failure(error is StudioUnavailable ? 3 : 1, error.localizedDescription)
        }
    }
}
