// The test server uses Network. scripts/model_store_check.py runs the same downloads on Linux.
#if canImport(Network)
import Foundation
import Network
import Testing
@testable import ProtokeProject

/// Downloads from a small server on this computer that can misbehave.
@Suite(.serialized) struct ModelStoreTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-models-\(UUID().uuidString)")
    static let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 >> 9) })
    static let small = Data("{}".utf8)
    static let model = PinnedModel(id: "test", title: "test model", repository: "a/b", revision: "c0", licence: "MIT", override: "TEST_MODEL_DIR", files: [
        .init("config.json", 2, FileIdentity.sha256(of: small)), .init("onnx/big.bin", Int64(big.count), FileIdentity.sha256(of: big)),
    ])
    let big = Self.big, small = Self.small, model = Self.model

    func store(_ server: ModelServer? = nil, _ extra: [String: String] = [:]) -> ModelStore {
        ModelStore(root: root.appendingPathComponent("models"), environment: ["HF_HOME": root.appendingPathComponent("hf").path,
                                                                            "HF_ENDPOINT": server.map { "http://127.0.0.1:\($0.port)" } ?? "https://localhost:1"]
            .merging(extra) { $1 })
    }

    func server(_ faults: [ModelServer.Fault] = []) async throws -> ModelServer {
        try await ModelServer(files: ["/a/b/resolve/c0/config.json": small, "/a/b/resolve/c0/onnx/big.bin": big], faults: faults)
    }

    func put(_ data: Data, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func shared() throws -> URL {
        let folder = root.appendingPathComponent("hf/hub/models--a--b/snapshots/c0")
        try put(small, folder.appendingPathComponent("config.json"))
        try put(big, folder.appendingPathComponent("onnx/big.bin"))
        return folder
    }

    @Test func installsOnceAndRemoves() async throws {
        let server = try await server(), store = store(server), seen = Seen()
        #expect(store.status(model).state == .absent)
        let done = try await store.install(model) { seen.add($0) }
        #expect(done.state == .ready && done.verified && done.removable == model.bytes && done.partial == 0)
        #expect(try Data(contentsOf: done.folder.appendingPathComponent("onnx/big.bin")) == big)
        #expect(seen.values == seen.values.sorted() && seen.values.last == model.bytes)
        #expect(server.requests.count == 2)
        try await store.install(model)
        #expect(server.requests.count == 2)
        let note = done.folder.appendingPathComponent("notes.txt")
        try put(Data("mine".utf8), note)
        #expect(try store.remove(model).state == .absent)
        #expect(FileManager.default.fileExists(atPath: note.path))
        try FileManager.default.removeItem(at: note)
        try store.remove(model)
        #expect(!FileManager.default.fileExists(atPath: store.own(model).deletingLastPathComponent().path))
    }

    @Test func aFileCanComeFromAnotherCommitWithoutChangingTheModel() async throws {
        let server = try await ModelServer(files: ["/a/b/resolve/c9/config.json": small, "/a/b/resolve/c0/onnx/big.bin": big], faults: [])
        let moved = PinnedModel(id: model.id, title: model.title, repository: model.repository, revision: model.revision, licence: model.licence, files: [
            .init("config.json", 2, FileIdentity.sha256(of: small), from: "c9"), model.files[1],
        ])
        let store = store(server), done = try await store.install(moved)
        #expect(done.state == .ready && done.folder == store.own(model) && store.status(model).state == .ready)
    }

    @Test func continuesAfterLostConnectionsAndBusyServers() async throws {
        let server = try await server([.none, .cut(1_000_000), .status(503), .cut(500_000)]), store = store(server)
        #expect(try await store.install(model, pause: .milliseconds(5)).state == .ready)
        // The system may drop bytes that a lost connection had not delivered yet.
        let starts = server.requests.compactMap(\.start)
        #expect(starts.count == 3 && starts[0] == starts[1] && (1...1_000_000).contains(starts[0]))
        #expect(starts[2] > starts[1] && starts[2] <= starts[1] + 500_000)
        #expect(try Data(contentsOf: store.own(model).appendingPathComponent("onnx/big.bin")) == big)
    }

    @Test func givesUpKeepingWhatArrived() async throws {
        let cut = try await server([.none, .cut(1_200_000)] + Array(repeating: .status(500), count: 9)), first = store(cut)
        await #expect(throws: ModelStore.Failure.self) { try await first.install(model, retries: 2, pause: .milliseconds(1)) }
        let kept = first.status(model).partial
        #expect((1...1_200_000).contains(kept) && first.status(model).state == .absent)
        #expect(first.status(model).removable == kept + 2)
        let next = try await server()
        try await store(next).install(model)
        #expect(next.requests.map(\.start) == [Int(kept)])
        #expect(try store(next).remove(model).removable == 0)
    }

    @Test func cancellingKeepsWhatArrived() async throws {
        let slow = try await server([.none, .slow]), store = store(slow), model = model, seen = Seen()
        let work = Task { try await store.install(model) { seen.add($0) } }
        while (seen.values.last ?? 0) < 200_000 { try await Task.sleep(for: .milliseconds(5)) }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(store.status(model).partial >= 200_000)
        let next = try await server()
        #expect(try await self.store(next).install(model).state == .ready)
        #expect((next.requests.first?.start ?? 0) >= 200_000)
    }

    @Test func aServerThatIgnoresTheRangeStartsOver() async throws {
        let server = try await server([.none, .cut(1_000_000), .whole]), store = store(server)
        #expect(try await store.install(model, pause: .milliseconds(1)).state == .ready)
        let other = try await self.server([.wrongRange]), again = self.store(other)
        try again.remove(model)
        try put(big.prefix(700_000), again.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)"))
        try put(small, again.own(model).appendingPathComponent("config.json"))
        #expect(try await again.install(model, pause: .milliseconds(1)).state == .ready)
    }

    @Test func wrongBytesAreNeverInstalled() async throws {
        let bad = try await server([.none, .wrong]), first = store(bad)
        await #expect(throws: ModelStore.Failure.self) { try await first.install(model, pause: .milliseconds(1)) }
        #expect(!FileManager.default.fileExists(atPath: first.own(model).appendingPathComponent("onnx/big.bin").path))
        #expect(first.status(model).partial == 0)
        let long = try await server(Array(repeating: .tooLong, count: 9))
        await #expect(throws: ModelStore.Failure.self) { try await store(long).install(model, retries: 1, pause: .milliseconds(1)) }
        // A bad start from an earlier download is thrown away once.
        let good = try await server(), third = store(good)
        try put(Data(repeating: 7, count: 900_000), third.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)"))
        #expect(try await third.install(model, pause: .milliseconds(1)).state == .ready)
        #expect(good.requests.compactMap(\.start) == [900_000])
    }

    @Test func aMissingFileOnTheServerIsNotTriedAgain() async throws {
        let server = try await server([.status(404)])
        await #expect(throws: ModelStore.Failure("The test model could not be downloaded: The model server answered 404.")) { try await store(server).install(model) }
        #expect(server.requests.count == 1)
    }

    @Test func aSharedCopyIsUsedAndNeverTouched() async throws {
        let folder = try shared(), server = try await server(), store = store(server)
        #expect(store.status(model).state == .ready && !store.status(model).verified && store.status(model).removable == 0)
        let done = try await store.install(model)
        #expect(server.requests.isEmpty && done.verified && done.folder.path == folder.path)
        #expect(try store.remove(model).state == .ready)
        // Damaged there: Protoke gets its own copy, and that one is used.
        try Data(repeating: 1, count: big.count).write(to: folder.appendingPathComponent("onnx/big.bin"))
        #expect(try store.verify(model).state == .damaged)
        #expect(try await store.install(model).folder.path == store.own(model).path)
        #expect(try Data(contentsOf: folder.appendingPathComponent("onnx/big.bin")) == Data(repeating: 1, count: big.count))
        // The other way round: the shared copy is used, and the damage is still told.
        try big.write(to: folder.appendingPathComponent("onnx/big.bin"))
        try Data(repeating: 2, count: big.count).write(to: store.own(model).appendingPathComponent("onnx/big.bin"))
        let told = try store.verify(model, again: true)
        #expect(told.state == .ready && told.ownDamaged && told.folder.path == folder.path)
    }

    @Test func damageIsFoundAndRepaired() async throws {
        let server = try await server(), store = store(server)
        let file = try await store.install(model).folder.appendingPathComponent("onnx/big.bin")
        let when = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
        var bytes = big
        bytes[5] ^= 1
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: file.path)
        #expect(try store.verify(model, again: true).state == .damaged)
        #expect(try await store.install(model).state == .ready)
        #expect(server.requests.count == 3)
        try big.prefix(9).write(to: file)
        #expect(store.status(model).state == .damaged)
    }

    @Test func linksAreReplacedButNotWrittenThrough() async throws {
        let server = try await server(), store = store(server), outside = root.appendingPathComponent("outside.bin")
        try put(Data("precious".utf8), outside)
        let link = store.own(model).appendingPathComponent("onnx/big.bin")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(try await store.install(model).state == .ready)
        #expect(try Data(contentsOf: outside) == Data("precious".utf8))
        // A link to good files counts as someone else's copy.
        try FileManager.default.removeItem(at: link)
        try big.write(to: outside)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(store.status(model).state == .ready && store.status(model).removable == 2)
        try store.remove(model)
        #expect(FileManager.default.fileExists(atPath: outside.path) && FileStamp.isLink(link))
        // A linked folder is left alone altogether.
        try FileManager.default.removeItem(at: store.own(model))
        let elsewhere = root.appendingPathComponent("elsewhere")
        try put(small, elsewhere.appendingPathComponent("config.json"))
        try FileManager.default.createSymbolicLink(at: store.own(model), withDestinationURL: elsewhere)
        await #expect(throws: ModelStore.Failure.self) { try await store.install(model) }
        try store.remove(model)
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path) == ["config.json"])
    }

    @Test func aLinkedFolderInsideIsLeftAlone() async throws {
        let server = try await server(), store = store(server), files = FileManager.default
        let outside = root.appendingPathComponent("models-of-mine"), theirs = Data(repeating: 3, count: big.count)
        for (inside, name) in [("onnx", "big.bin"), (".partial", model.files[1].sha256)] {
            try? files.removeItem(at: outside)
            try? files.removeItem(at: store.own(model))
            try put(theirs, outside.appendingPathComponent(name))
            try files.createDirectory(at: store.own(model), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: store.own(model).appendingPathComponent(inside), withDestinationURL: outside)
            #expect(store.status(model).removable == 0 && store.status(model).partial == 0)
            await #expect(throws: ModelStore.Failure.self) { try await store.install(model) }
            try store.remove(model)
            #expect(try Data(contentsOf: outside.appendingPathComponent(name)) == theirs)
        }
        // A link where the unfinished download goes is replaced.
        try? files.removeItem(at: store.own(model))
        let mine = root.appendingPathComponent("mine.txt"), part = store.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)")
        try put(Data("precious".utf8), mine)
        try files.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: part, withDestinationURL: mine)
        #expect(try await store.install(model).state == .ready)
        #expect(try Data(contentsOf: mine) == Data("precious".utf8))
    }

    @Test func aPageInsteadOfTheFileCostsNothing() async throws {
        let fresh = try await server([.none, .page]), first = store(fresh)
        #expect(try await first.install(model, pause: .milliseconds(1)).state == .ready)
        #expect(fresh.requests.map(\.start) == [nil, nil, nil])
        try first.remove(model)
        let later = try await server([.page, .openPage]), second = store(later)
        try put(small, second.own(model).appendingPathComponent("config.json"))
        try put(big.prefix(2_900_000), second.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)"))
        #expect(try await second.install(model, pause: .milliseconds(1)).state == .ready)
        #expect(later.requests.map(\.start) == [2_900_000, 2_900_000, 2_900_000])
        // Not a page, and without a length: only its end shows that it was wrong.
        for faults in [[ModelServer.Fault.openAnswer], [.openAnswer, .openAnswer]] {
            try second.remove(model)
            let odd = try await server(faults), third = store(odd)
            try put(small, third.own(model).appendingPathComponent("config.json"))
            try put(big.prefix(2_900_000), third.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)"))
            #expect(try await third.install(model, pause: .milliseconds(1)).state == .ready)
            #expect(odd.requests.allSatisfy { $0.start == 2_900_000 } && odd.requests.count == faults.count + 1)
        }
        // A server that always begins again and never finishes is given up on.
        try second.remove(model)
        let stuck = try await server((0..<40).map { .cutWhole($0 % 2 == 0 ? 500_000 : 900_000) }), patient = store(stuck)
        try put(small, patient.own(model).appendingPathComponent("config.json"))
        try put(big.prefix(1_000_000), patient.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)"))
        await #expect(throws: ModelStore.Failure.self) { try await patient.install(model, pause: .milliseconds(1)) }
        #expect(stuck.requests.count == 5)
        // Killed while an answer began again: the longer of the two counts.
        for (left, next) in [(2_950_000, 2_950_000), (1_000, 2_900_000)] {
            try second.remove(model)
            let calm = try await server([]), killed = store(calm)
            let part = killed.own(model).appendingPathComponent(".partial/\(model.files[1].sha256)")
            try put(small, killed.own(model).appendingPathComponent("config.json"))
            try put(big.prefix(2_900_000), part)
            try put(big.prefix(left), part.appendingPathExtension("whole"))
            #expect(killed.status(model).partial == Int64(next))
            #expect(try await killed.install(model, pause: .milliseconds(1)).state == .ready)
            #expect(calm.requests.map(\.start) == [next])
        }
        try second.remove(model)
        let start = try await server([.none, .openAnswer]), fourth = store(start)
        #expect(try await fourth.install(model, pause: .milliseconds(1)).state == .ready)
        #expect(start.requests.map(\.start) == [nil, nil, nil])
        #expect(!FileManager.default.fileExists(atPath: fourth.own(model).appendingPathComponent(".partial").path))
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func aCopyThatCannotBeReadIsPassedOver() async throws {
        let folder = try shared(), server = try await server(), store = store(server)
        let file = folder.appendingPathComponent("onnx/big.bin").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file) }
        #expect(store.status(model).state != .ready)
        #expect(try await store.install(model).folder.path == store.own(model).path)
    }

    @Test(.enabled(if: !Paths.isWindows, "uses a shell script")) func damageIsReportedEvenWhenItCannotBeRecorded() async throws {
        let server = try await server(), store = store(server), files = FileManager.default
        let file = try await store.install(model).folder.appendingPathComponent("onnx/big.bin")
        try Data(repeating: 1, count: big.count).write(to: file)
        try files.removeItem(at: store.root.appendingPathComponent("checked.json"))
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.root.path) }
        #expect(try store.verify(model).state == .damaged)
    }

    @Test func installingDoesNotTrustEarlierChecks() async throws {
        let server = try await server(), store = store(server)
        let file = try await store.install(model).folder.appendingPathComponent("onnx/big.bin")
        let when = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
        try Data(repeating: 1, count: big.count).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: file.path)
        try await store.install(model)
        #expect(try Data(contentsOf: file) == big)
    }

    @Test func theSharedCacheIsFoundWhereItsOwnToolsPutIt() throws {
        let hub = try shared().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let moved = root.appendingPathComponent("caches/huggingface/hub")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: hub, to: moved)
        for environment in [["HUGGINGFACE_HUB_CACHE": moved.path, "HF_HOME": "/nowhere"], ["XDG_CACHE_HOME": root.appendingPathComponent("caches").path]] {
            #expect(ModelStore(root: root.appendingPathComponent("models"), environment: environment).status(model).state == .ready)
        }
    }

    @Test func offlineMeansNoDownload() async throws {
        let server = try await server()
        for name in ["HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE"] {
            await #expect(throws: ModelStore.Failure.self) { try await store(server, [name: "1"]).install(model) }
        }
        #expect(server.requests.isEmpty)
    }

    @Test func oneInstallationAtATime() async throws {
        let slow = try await server([.none, .slow]), store = store(slow), model = model, seen = Seen()
        let work = Task { try await store.install(model) { seen.add($0) } }
        while seen.values.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await #expect(throws: ModelStore.Failure("Another copy of Protoke is already working on the test model.")) { try await store.install(model) }
        #expect(throws: ModelStore.Failure.self) { try store.remove(model) }
        work.cancel()
        _ = try? await work.value
    }

    /// A model without a public address: nothing to download, unless someone names where it is.
    @Test func anUnpublishedModelInstallsOnlyFromANamedAddress() async throws {
        let staged = PinnedModel(id: "test", title: "test model", repository: "test", revision: "1.0.0", licence: "MIT", staging: "TEST_SOURCE", files: model.files)
        #expect(!store().isOffered(staged) && store().isOffered(model))
        await #expect(throws: ModelStore.Failure("The test model is not published yet, so it cannot be downloaded.")) { try await store().install(staged) }
        await #expect(throws: ModelStore.Failure("TEST_SOURCE must be an https address.")) { try await store(nil, ["TEST_SOURCE": "http://example.com/m"]).install(staged) }
        let server = try await ModelServer(files: ["/m/config.json": small, "/m/onnx/big.bin": big], faults: [])
        let named = store(nil, ["TEST_SOURCE": "http://127.0.0.1:\(server.port)/m"])
        #expect(named.isOffered(staged))
        #expect(try await named.install(staged).state == .ready)
        // Installed, it needs no address any more.
        #expect(store().status(staged).state == .ready)
        #expect(try store().remove(staged).state == .absent)
    }

    @Test func theSoundTimingModelCarriesItsCreditsAndComesFromItsOwnRelease() throws {
        let model = ModelCatalogue.wordSounds, files = model.files
        #expect(Set(files.map(\.name)) == ["word-sounds.json", "manifest.json", "NOTICE.txt", "CC-BY-4.0.txt", "CC0-1.0.txt"])
        let plain = ModelStore(root: root, environment: [:]), named = ModelStore(root: root, environment: ["PROTOKE_WORD_SOUNDS_SOURCE": "https://example.com/m"])
        #expect(plain.isOffered(model))
        #expect(try plain.address(model, files[0]).absoluteString == "https://github.com/snepssen/protoke/releases/download/sound-timing-\(model.revision)/word-sounds.json")
        #expect(try named.address(model, files[0]).absoluteString == "https://example.com/m/word-sounds.json")
    }

    @Test func anOverrideComesFirstAndPlainAddressesAreRefused() async throws {
        let folder = try shared()
        #expect(store(nil, ["TEST_MODEL_DIR": folder.path, "HF_HOME": "/nowhere"]).status(model).folder.path == folder.path)
        await #expect(throws: ModelStore.Failure("HF_ENDPOINT must be an https address.")) {
            try await store(nil, ["HF_HOME": "/nowhere", "HF_ENDPOINT": "http://example.com"]).install(model)
        }
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int64] = []
    func add(_ value: Int64) { lock.lock(); all.append(value); lock.unlock() }
    var values: [Int64] { lock.lock(); defer { lock.unlock() }; return all }
}

/// Answers one request per connection; `faults` apply to requests in order.
final class ModelServer: @unchecked Sendable {
    enum Fault { case none, cut(Int), status(Int), whole, wrongRange, wrong, tooLong, page, openPage, openAnswer, cutWhole(Int), slow }
    struct Request { let path: String, start: Int? }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "model-server")
    private let files: [String: Data]
    private var faults: [Fault]
    private var log: [Request] = []
    var port: UInt16 { listener.port!.rawValue }
    var requests: [Request] { queue.sync { log } }

    init(files: [String: Data], faults: [Fault]) async throws {
        self.files = files
        self.faults = faults
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, _ in
            let lines = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")
            let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let start = lines.first { $0.lowercased().hasPrefix("range: bytes=") }.flatMap { Int($0.dropFirst(13).dropLast()) }
            log.append(Request(path: path, start: start))
            answer(connection, files[path] ?? Data(), start, faults.isEmpty ? .none : faults.removeFirst())
        }
    }

    private func answer(_ connection: NWConnection, _ file: Data, _ start: Int?, _ fault: Fault) {
        var body = file.dropFirst(start ?? 0), head = "HTTP/1.1 200 OK\r\n", from = start ?? 0
        switch fault {
        case .status(let code): return send(connection, "HTTP/1.1 \(code) No\r\nContent-Length: 0\r\n\r\n", Data())
        case .page: return send(connection, "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 12\r\n\r\n", Data("<p>Later</p>".utf8))
        case .openPage: return send(connection, "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n\r\n", Data("<p>Later</p>".utf8))
        case .openAnswer: return send(connection, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n", Data("10\r\n{\"error\":\"busy\"}\r\n0\r\n\r\n".utf8))
        case .whole, .cutWhole: body = file[...]; from = 0
        case .wrongRange: from += 1
        case .wrong: body = Data(repeating: 9, count: body.count)[...]
        case .tooLong: body = (Data(body) + Data(count: 10))[...]
        default: break
        }
        if from > 0 { head = "HTTP/1.1 206 Partial\r\nContent-Range: bytes \(from)-\(file.count - 1)/\(file.count)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        switch fault {
        case .cut(let count), .cutWhole(let count):
            connection.send(content: Data(head.utf8) + body.prefix(count), completion: .contentProcessed { [queue] _ in
                queue.asyncAfter(deadline: .now() + 0.05) { connection.cancel() }
            })
        case .slow: drip(connection, Data(head.utf8) + body)
        default: send(connection, head, Data(body))
        }
    }

    private func send(_ connection: NWConnection, _ head: String, _ body: Data) {
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func drip(_ connection: NWConnection, _ rest: Data) {
        guard !rest.isEmpty else { return connection.cancel() }
        connection.send(content: Data(rest.prefix(20_000)), completion: .contentProcessed { [self] error in
            guard error == nil else { return }
            queue.asyncAfter(deadline: .now() + 0.01) { self.drip(connection, Data(rest.dropFirst(20_000))) }
        })
    }
}
#endif
