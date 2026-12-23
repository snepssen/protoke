import Foundation
import ProtokeDirector
import ProtokeNumerics

/// A word as the timing files spell it. Fields this version does not know stay.
typealias Word = PyDict

extension PyDict {
    var start: Double { self["start"]?.number ?? 0 }
    var end: Double { self["end"]?.number ?? 0 }
    var text: String { self["text"]?.string ?? "" }
    /// `word.get("timing_reliable", True)`: false for words that are shown but never highlighted.
    var reliable: Bool { self["timing_reliable"]?.truthy ?? true }
    var manual: Bool { flag("manual") }
    func flag(_ key: String) -> Bool { self[key]?.truthy ?? false }
    /// `dict(word, …)`.
    func with(_ changes: (String, PyValue)...) -> PyDict {
        var copy = self
        for (key, value) in changes { copy[key] = value }
        return copy
    }
}

/// Words in reading order and the lyric lines that hold them, as positions.
/// `lines` is nil when nothing says where lines break.
public struct Timeline: Equatable, Sendable {
    public var words: [PyDict]
    public var lines: [[Int]]?

    public init(words: [PyDict], lines: [[Int]]?) {
        self.words = words
        self.lines = lines
    }

    /// Lines of words, in order.
    init(_ lines: [[PyDict]]) {
        words = lines.flatMap { $0 }
        var next = 0
        self.lines = lines.map { line in
            defer { next += line.count }
            return Array(next..<next + line.count)
        }
    }
}

extension PyValue {
    /// Python's `==`: `1 == 1.0 == True`, and tables ignore their order.
    func equals(_ other: PyValue) -> Bool {
        if let a = number, let b = other.number { return a == b }
        switch (self, other) {
        case (.none, .none): return true
        case let (.str(a), .str(b)): return a.utf8.elementsEqual(b.utf8)
        case let (.list(a), .list(b)): return a.count == b.count && zip(a, b).allSatisfy { $0.equals($1) }
        case let (.dict(a), .dict(b)): return a.count == b.count && a.keys.allSatisfy { key in b[key].map { a[key]!.equals($0) } ?? false }
        default: return false
        }
    }

    /// `type(value) in (float, int) and math.isfinite(value)`.
    var finite: Double? {
        switch self {
        case .int, .float: number.flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    /// Python's `value or …`. (`nil` in a closure that answers a `PyValue` would mean null, not nothing.)
    var ifTruthy: PyValue? { truthy ? .some(self) : Optional<PyValue>.none }

    var integer: Int? { if case .int(let value) = self { value } else { nil } }
    var truth: Bool? { if case .bool(let value) = self { value } else { nil } }
}

/// Text by code points, as Python counts and slices it.
func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

extension String {
    var scalarCount: Int { unicodeScalars.count }
}

/// Reads a JSON object, or an empty one when the file is missing or damaged.
func readTable(_ path: String, limit: Int = .max) -> PyDict {
    guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size <= limit,
          let data = FileManager.default.contents(atPath: path), let value = try? PyValue.parse(data) else { return PyDict() }
    return value.dictValue ?? PyDict()
}
