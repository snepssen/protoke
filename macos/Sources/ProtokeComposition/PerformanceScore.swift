import Foundation

/// A performance score, `protoke.performance/1`: curves on one clock and dated events, made before the song is drawn.
///
/// Preview, export and any jump in the song read the same numbers. A project keeps them beside its scene plan.
public struct PerformanceScore: Sendable {
    public static let schema = "protoke.performance/1"
    /// Curves that only run on, such as a distance, reach further than 16 bits resolve.
    static let widest = 16.0

    public let rate: Int, count: Int, seed: Int
    public let tracks: [String: [Float]]
    /// Time, strength, kind and a number of its own for each event, in the order of time.
    public let events: [String: [SIMD4<Float>]]
    /// What the score was read from. A project keeps exactly that, however often it is opened and saved.
    private let source: Data?

    public init(rate: Int, count: Int, seed: Int, tracks: [String: [Float]], events: [String: [SIMD4<Float>]]) {
        (self.rate, self.count, self.seed, self.tracks, self.events, source) = (rate, count, seed, tracks, events, nil)
    }

    /// The value at a time in microseconds, on a straight line between two samples.
    public func value(_ track: String, at time: Int64) -> Float {
        guard let values = tracks[track], let last = values.last else { return 0 }
        let place = max(0, time) * Int64(rate), index = Int(place / 1_000_000)
        guard index + 1 < values.count else { return last }
        return values[index] + (values[index + 1] - values[index]) * (Float(place % 1_000_000) / 1_000_000)
    }

    /// Up to `count` events that have begun, the latest first.
    public func latest(_ name: String, at seconds: Double, count: Int) -> ReversedCollection<ArraySlice<SIMD4<Float>>> {
        let rows = events[name] ?? []
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if Double(rows[middle].x) <= seconds { low = middle + 1 } else { high = middle }
        }
        return rows[max(0, low - count)..<low].reversed()
    }

    // MARK: File

    private struct Row: Codable { let at: Int, low: Float?, high: Float? }
    private struct File: Codable {
        let schema: String, rate: Int, count: Int, seed: Int
        let tracks: [String: Row], events: [String: [[Float]]], data: Data
    }
    public struct Damaged: LocalizedError { public var errorDescription: String? { "The performance score is damaged." } }

    public init(_ data: Data) throws {
        guard data.count <= 256 * 1024 * 1024, let file = try? JSONDecoder().decode(File.self, from: data), file.schema == Self.schema, (1...240).contains(file.rate),
              (1...20_000_000).contains(file.count), file.tracks.count <= 1024 else { throw Damaged() }
        (rate, count, seed, source) = (file.rate, file.count, file.seed, data)
        events = try file.events.mapValues { rows in
            let rows = try rows.map { row in
                guard row.count == 4, row.allSatisfy(\.isFinite) else { throw Damaged() }
                return SIMD4(row[0], row[1], row[2], row[3])
            }
            guard zip(rows, rows.dropFirst()).allSatisfy({ $0.x <= $1.x }) else { throw Damaged() }
            return rows
        }
        let bytes = file.data
        tracks = try file.tracks.mapValues { row in
            let isWhole = row.low == nil, wide = isWhole ? 4 : 2
            guard row.at >= 0, row.at <= bytes.count, file.count <= (bytes.count - row.at) / wide else { throw Damaged() }
            let low = row.low ?? 0, step = ((row.high ?? 0) - low) / 65535
            let values = bytes.withUnsafeBytes { raw in
                (0..<file.count).map { i in
                    isWhole ? Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: row.at + i * 4, as: UInt32.self)))
                        : low + Float(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: row.at + i * 2, as: UInt16.self))) * step
                }
            }
            guard values.allSatisfy(\.isFinite) else { throw Damaged() }
            return values
        }
    }

    /// The same score always gives the same bytes.
    public func data() -> Data {
        if let source { return source }
        var bytes = Data(), rows: [String: Row] = [:]
        for name in tracks.keys.sorted() {
            let values = tracks[name]!, low = values.min() ?? 0, high = values.max() ?? 0
            bytes.append(Data(count: (4 - bytes.count % 4) % 4))
            let at = bytes.count
            if Double(high - low) > Self.widest {
                rows[name] = Row(at: at, low: nil, high: nil)
                for value in values { withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
            } else {
                rows[name] = Row(at: at, low: low, high: high)
                let scale = high > low ? 65535 / (high - low) : 0
                for value in values { withUnsafeBytes(of: UInt16(min(65535, max(0, ((value - low) * scale).rounded()))).littleEndian) { bytes.append(contentsOf: $0) } }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try! encoder.encode(File(schema: Self.schema, rate: rate, count: count, seed: seed, tracks: rows, events: events.mapValues { $0.map { [$0.x, $0.y, $0.z, $0.w] } }, data: bytes))
    }
}
