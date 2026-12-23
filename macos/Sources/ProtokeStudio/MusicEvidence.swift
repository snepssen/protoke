import Foundation
import ProtokeAudio
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// `stem_evidence.analyse`: every stem of a song measured on the same frames,
/// from the cache when it has been measured before.
struct MusicEvidence {
    struct Source { let track: StemSources.Track, measure: StemMeasure, signature: String, isReused: Bool }
    static let version = 3
    static let qualities = ["standard": 480, "detailed": 240]

    let step, duration: Int
    let sources: [Source]
    var warnings: [String] = []

    enum Curve { case single([Float]), double([Double]) }

    init(step: Int, duration: Int, sources: [Source]) { (self.step, self.duration, self.sources) = (step, duration, sources) }

    /// Evidence that a prepared song already holds. Its events stay with the song.
    init?(_ saved: PyValue?, numbers: (PyValue?) -> [Double]?) {
        guard let saved, let step = saved["stepUs"]?.integer, let duration = saved["durationUs"]?.integer, let rows = saved["sources"]?.listValue, !rows.isEmpty else { return nil }
        var sources: [Source] = []
        for row in rows {
            guard let id = row["id"]?.string, let role = row["role"]?.string, let path = row["path"]?.string, let features = row["features"]?.dictValue else { return nil }
            func text(_ key: String) -> String { row[key]?.string ?? "" }
            func whole(_ key: String) -> Int { row[key]?.integer ?? 0 }
            var values: [String: [Float]] = [:]
            for name in StemMeasure.fields + ["density"] {
                guard let curve = numbers(features[name]) else { return nil }
                values[name] = curve.map(Float.init)
            }
            sources.append(Source(track: .init(id: id, role: role, path: path, sha256: text("sha256"), origin: text("origin"), offset: whole("offsetUs"), duration: whole("durationUs"),
                                               rate: whole("sampleRate"), channels: whole("channels"), encodedOrigin: whole("encodedOriginUs")),
                                  measure: StemMeasure(values: values, events: []), signature: text("signature"), isReused: true))
        }
        guard sources.contains(where: { $0.track.role == "master" }) else { return nil }
        (self.step, self.duration, self.sources) = (step, duration, sources)
    }

    /// - cache: the `musical` folder. Nil measures without keeping anything.
    init(_ tracks: [StemSources.Track], quality: String, cache: String?, ffmpeg: String?, cancelled: @Sendable () -> Bool = { false }, progress: (Double, String) -> Void = { _, _ in }) throws {
        duration = tracks[0].duration
        // Long recordings are measured more coarsely, so the memory they take stays bounded.
        let hop = max(Self.qualities[quality] ?? 480, 24 * Int((Double(duration) / 150_000_000).rounded(.up)))
        step = Int((Double(hop) * 1e6 / Double(StemMeasure.rate)).rounded(.toNearestOrEven))
        var sources: [Source] = []
        for (index, track) in tracks.enumerated() {
            progress(Double(index) / Double(tracks.count), "Measuring \(track.role)…")
            let decoder: PyValue = (try? AudioDecoder.info(URL(fileURLWithPath: track.path))) != nil ? "native" : .str(Self.identity(ffmpeg))
            let measured = Self.key(["native", .int(StemMeasure.version), .int(Self.version), .int(StemMeasure.rate), .int(hop), .str(track.sha256), .str(track.role), decoder])
            let file = cache.map { "\($0)/features/\(measured).f32" }, reused = file.flatMap { Self.read($0) }
            var measure: StemMeasure
            if let reused { measure = StemMeasure(values: reused, events: []) } else {
                measure = try StemMeasure(SongAudio.floats(track.path, rate: StemMeasure.rate, ffmpeg: ffmpeg), hop: hop, role: track.role, cancelled: cancelled)
            }
            measure.findEvents(id: track.id, role: track.role, offset: track.offset, step: step, duration: duration)
            if reused == nil, let file { try? Self.write(measure.values, to: file) }
            sources.append(Source(track: track, measure: measure, signature: Self.key([.str(measured), .str(track.id), .int(track.offset), .int(duration)]), isReused: reused != nil))
        }
        self.sources = sources
    }

    var master: Source { sources.first { $0.track.role == "master" }! }

    /// A separate voice that runs along with the song from its start.
    var voice: String? {
        sources.first { $0.track.role == "vocals" && $0.track.offset == 0 && abs($0.track.duration - duration) < 75_000 }?.track.path
    }

    /// The measurements in the order the reference writes them.
    private static let order = StemMeasure.fields.flatMap { $0 == "localTempo" ? ["pitchMovement", $0] : [$0] } + ["density"]

    /// The evidence as a prepared song keeps it, with the measurements put through `store`.
    func section(_ store: (Curve) -> PyValue) -> PyDict {
        PyDict([("version", .int(Self.version)), ("stepUs", .int(step)), ("durationUs", .int(duration)), ("sources", .list(sources.map { source in
            .dict(source.track.row.with(("features", .dict(PyDict(Self.order.map { ($0, store($0 == "pitchMovement" ? .double(source.measure.pitchMovement) : .single(source.measure.values[$0]!))) }))),
                                        ("events", .list(source.measure.events)), ("signature", .str(source.signature))))
        })), ("warnings", .list(warnings.map(PyValue.str)))])
    }

    // MARK: Cache

    static func key(_ parts: [PyValue]) -> String { FileIdentity.sha256(of: PyValue.list(parts).dumped()) }
    static func identity(_ tool: String?) -> String {
        guard let tool, let facts = try? FileManager.default.attributesOfItem(atPath: ProjectManifest.realPath(tool)) else { return "" }
        return "\(tool) \(facts[.size] as? Int ?? 0) \((facts[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }

    private static let mark = "protoke-f32/1"
    private static func write(_ values: [String: [Float]], to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let names = values.keys.sorted(), count = values[names[0]]!.count
        var body = Data(capacity: names.count * count * 4)
        for name in names { for value in values[name]! { withUnsafeBytes(of: value.bitPattern.littleEndian) { body.append(contentsOf: $0) } } }
        let head = PyValue.dict(PyDict([("format", .str(mark)), ("count", .int(count)), ("fields", .list(names.map(PyValue.str))), ("sha256", .str(FileIdentity.sha256(of: body)))]))
        try writeAtomically(head.dumped() + Data("\n".utf8) + body, toPath: path)
    }

    /// Nil for anything that is not whole.
    private static func read(_ path: String) -> [String: [Float]]? {
        guard let data = FileManager.default.contents(atPath: path), let end = data.firstIndex(of: 10), let head = try? PyValue.parse(data[..<end]), head["format"]?.string == mark,
              let count = head["count"]?.integer, count > 0, let names = head["fields"]?.listValue?.compactMap(\.string), Set(StemMeasure.fields + ["density"]).isSubset(of: names),
              data.count - end - 1 == names.count * count * 4 else { return nil }
        let body = Data(data[(end + 1)...])
        guard FileIdentity.sha256(of: body) == head["sha256"]?.string else { return nil }
        return body.withUnsafeBytes { raw in
            Dictionary(uniqueKeysWithValues: names.enumerated().map { index, name in
                (name, (0..<count).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: (index * count + $0) * 4, as: UInt32.self))) })
            })
        }
    }
}
