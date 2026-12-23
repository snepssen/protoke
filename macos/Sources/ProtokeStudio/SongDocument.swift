import Foundation
import ProtokeDirector
import ProtokeProject

/// Writes an opened song back as a document (`prepared_song.write`): what was
/// read, with the choices made since. Measurements are copied, never made again.
enum SongDocument {
    /// - snapshot: the scene plan in use.
    static func write(_ song: PreparedState, snapshot: PyDict?, stems: [PyValue]?, into folder: String) throws -> String {
        let folder = ProjectManifest.realPath(folder)
        var document = song.document
        func change(_ section: String, _ rows: (String, PyValue)...) {
            guard let known = document[section]?.dictValue else { return }
            var changed = known
            for (key, value) in rows { changed[key] = value }
            document[section] = .dict(changed)
        }
        func path(_ value: String?) -> PyValue { value.map { .dict(PyDict([("$path", .str($0))])) } ?? .none }

        change("media", ("master", path(song.audio)), ("cover", song.hasNeutralCover ? .none : path(song.cover)), ("neutralCover", .bool(song.hasNeutralCover)))
        document["settings"] = .dict(song.settings)
        for name in ["written", "performance", "observation"] {
            guard let draft = song.drafts[name], let row = document["timing"]?[name]?.dictValue else { continue }
            change("timing", (name, .dict(row.with(("edits", path(draft.path))))))
        }
        if let source = song.timingSource { change("timing", ("source", .str(source)), ("generated", .bool(source == "performance"))) }
        if let mode = song.pilotChoice, let pilot = document["acoustic"]?["pilot"]?.dictValue { change("acoustic", ("pilot", .dict(pilot.with(("mode", .str(mode)))))) }
        if let measured = song.measured { change("music", ("analysis", .dict(measured))) }
        if let stems { change("music", ("stems", .list(stems))) }
        change("direction", ("snapshot", snapshot.map(PyValue.dict) ?? .none))
        if song.cover != song.sections["media"]?["cover"]?.string { change("direction", ("artwork", .none)) }
        if let found = song.artwork, !song.hasNeutralCover, found.path == song.cover {
            change("direction", ("artwork", .dict(PyDict([("identity", found.identity), ("analysis", files(found.analysis))]))))
        }

        return try write(document, song, into: folder)
    }

    /// Writes a song that was just prepared. Its long lists still stand in it.
    static func write(_ document: PyDict, into folder: String) throws -> String { try write(document, nil, into: ProjectManifest.realPath(folder)) }

    private static func write(_ document: PyDict, _ song: PreparedState?, into folder: String) throws -> String {
        var writer = Writer(song: song)
        var fields: [(String, PyValue)] = []
        for key in document.keys where key != "files" && key != "arrays" { fields.append((key, try writer.value(document[key]!))) }
        // The arrays get a name of their own each time, so the earlier document stays whole until this one replaces it.
        let sum = FileIdentity.sha256(of: writer.data), arrays = sum.prefix(16) + "-" + PreparedSong.arrays, target = TrackDiscovery.join(folder, PreparedSong.document)
        try writeAtomically(writer.data, toPath: TrackDiscovery.join(folder, String(arrays)))
        fields.append(("arrays", .str(String(arrays))))
        fields.append(("files", .dict(PyDict([(String(arrays), .dict(PyDict([("sha256", .str(sum)), ("bytes", .int(writer.data.count))])))]))))
        try writeAtomically(PyValue.dict(PyDict(fields)).dumped(), toPath: target)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix("-" + PreparedSong.arrays) && name != arrays {
            try? FileManager.default.removeItem(atPath: TrackDiscovery.join(folder, name))
        }
        return target
    }

    /// The analysis with the pictures made from it as files the document needs.
    private static func files(_ value: PyValue) -> PyValue {
        switch value {
        case .list(let items): .list(items.map(files))
        case .dict(let row): .dict(PyDict(row.keys.map { ($0, files(row[$0]!)) }))
        case .str(let text) where Paths.isAbsolute(text) && TrackDiscovery.isFile(text): .dict(PyDict([("$path", .str(text))]))
        default: value
        }
    }

    private struct Writer {
        /// Where arrays and file references come from.
        let song: PreparedState?
        var data = Data()
        static let inline = 48

        private mutating func store(_ bytes: Data, _ type: String, _ shape: [Int]) -> PyDict {
            data.append(Data(count: (8 - data.count % 8) % 8))
            let start = data.count
            data.append(bytes)
            return PyDict([("$array", .int(start)), ("type", .str(type)), ("shape", .list(shape.map(PyValue.int)))])
        }

        mutating func value(_ item: PyValue) throws -> PyValue {
            switch item {
            case .dict(let row):
                if let song, let start = row["$array"]?.integer, let type = row["type"]?.string, let shape = row["shape"]?.listValue?.compactMap(\.integer) {
                    let first = song.arrays.startIndex + start, size = shape.reduce(type == "f8" ? 8 : 4, *)
                    var kept = store(Data(song.arrays[first..<first + size]), type, shape)
                    if let measured = row["measured"] { kept["measured"] = measured }
                    return .dict(kept)
                }
                // References are followed from where the document was read.
                if let name = row["$asset"]?.string {
                    guard let path = song?.assets?[name] else { throw PreparedState.Unsupported.incomplete }
                    return .dict(PyDict([("$path", .str(path))]))
                }
                if let song, let name = row["$file"]?.string { return .dict(PyDict([("$path", .str(TrackDiscovery.join(song.folder, name)))])) }
                return .dict(PyDict(try row.keys.map { ($0, try value(row[$0]!)) }))
            case .list(let items): return try numbers(items) ?? .list(items.map { try value($0) })
            default: return item
            }
        }

        /// A long list of one kind of number, or rows of them, as an array.
        private mutating func numbers(_ items: [PyValue]) -> PyValue? {
            let width = items.first?.listValue?.count
            guard items.count * (width ?? 1) >= Self.inline else { return nil }
            var flat = items
            if let width {
                guard items.allSatisfy({ $0.listValue?.count == width }) else { return nil }
                flat = items.flatMap { $0.listValue! }
            }
            let shape = width.map { [items.count, $0] } ?? [items.count]
            var bytes = Data(capacity: flat.count * 8)
            switch flat[0] {
            case .float:
                for item in flat { guard case .float(let number) = item else { return nil }; withUnsafeBytes(of: number.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
                return .dict(store(bytes, "f8", shape))
            case .int:
                for item in flat { guard case .int(let number) = item, let small = Int32(exactly: number) else { return nil }; withUnsafeBytes(of: small.littleEndian) { bytes.append(contentsOf: $0) } }
                return .dict(store(bytes, "i4", shape))
            default: return nil
            }
        }
    }
}
