import Foundation
import ProtokeNumerics
import ProtokeProject

/// A JSON value with Python's semantics: ints and floats stay distinct, and
/// dictionaries keep insertion order (assigning an existing key keeps its
/// position). It writes the same bytes as Python's `json.dump`.
public indirect enum PyValue: Equatable, Sendable {
    case none
    case bool(Bool)
    case int(Int)
    case float(Double)
    case str(String)
    case list([PyValue])
    case dict(PyDict)

    // MARK: Access

    public subscript(key: String) -> PyValue? {
        if case .dict(let d) = self { return d[key] }
        return nil
    }

    public func get(_ key: String, _ fallback: PyValue = .none) -> PyValue { self[key] ?? fallback }

    public var dictValue: PyDict? { if case .dict(let d) = self { d } else { nil } }
    public var listValue: [PyValue]? { if case .list(let l) = self { l } else { nil } }
    public var string: String? { if case .str(let s) = self { s } else { nil } }

    /// A Python number (bool counts, as in Python arithmetic).
    public var number: Double? {
        switch self {
        case .int(let i): Double(i)
        case .float(let f): f
        case .bool(let b): b ? 1 : 0
        default: nil
        }
    }

    /// `isinstance(value, (int, float))`; bool is an int in Python.
    public var isNumber: Bool { number != nil }
    public var isNone: Bool { self == .none }

    /// Python truthiness.
    public var truthy: Bool {
        switch self {
        case .none: false
        case .bool(let b): b
        case .int(let i): i != 0
        case .float(let f): f != 0
        case .str(let s): !s.isEmpty
        case .list(let l): !l.isEmpty
        case .dict(let d): !d.isEmpty
        }
    }

    public static func number(_ value: Double) -> PyValue { .float(value) }

    // MARK: Conversion

    public init(_ json: OrderedJSON) throws {
        switch json {
        case .null: self = .none
        case .bool(let b): self = .bool(b)
        case .string(let s): self = .str(s)
        case .array(let items): self = .list(try items.map(PyValue.init))
        case .object(let fields):
            var d = PyDict()
            for (key, value) in fields { d[key] = try PyValue(value) }
            self = .dict(d)
        case .number(let literal):
            if literal == "NaN" { self = .float(.nan) }
            else if literal == "Infinity" { self = .float(.infinity) }
            else if literal == "-Infinity" { self = .float(-.infinity) }
            else if !literal.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }), let i = Int(literal) { self = .int(i) }
            else if let f = Double(literal) { self = .float(f) }
            else { throw DirectorError("Unsupported number \(literal).") }
        }
    }

    public static func parse(_ data: Data) throws -> PyValue { try PyValue(OrderedJSON.parse(data)) }

    // MARK: Writing

    /// `json.dump(value, ensure_ascii=False)`, as `lyric_sync.write_json` writes.
    public func dumped() -> Data {
        var out = ""
        write(into: &out, sortKeys: false, compact: false, ascii: false)
        return Data(out.utf8)
    }

    /// `json.dumps(value, ensure_ascii=False, separators=(",", ":"))`.
    package func dumpedCompact() -> Data {
        var out = ""
        write(into: &out, sortKeys: false, compact: true, ascii: false)
        return Data(out.utf8)
    }

    /// `json.dumps(value)`.
    package func dumpedASCII() -> Data {
        var out = ""
        write(into: &out, sortKeys: false, compact: false, ascii: true)
        return Data(out.utf8)
    }

    /// `json.dumps(value, sort_keys=True)`.
    package func dumpedSorted() -> Data {
        var out = ""
        write(into: &out, sortKeys: true, compact: false, ascii: true)
        return Data(out.utf8)
    }

    /// `json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False)`.
    public func canonical() throws -> Data {
        if containsNonFinite { throw DirectorError("Out of range float values are not JSON compliant") }
        var out = ""
        write(into: &out, sortKeys: true, compact: true, ascii: true)
        return Data(out.utf8)
    }

    private var containsNonFinite: Bool {
        switch self {
        case .float(let f): !f.isFinite
        case .list(let l): l.contains { $0.containsNonFinite }
        case .dict(let d): d.values.contains { $0.containsNonFinite }
        default: false
        }
    }

    private func write(into out: inout String, sortKeys: Bool, compact: Bool, ascii: Bool) {
        switch self {
        case .none: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .float(let f): out += OrderedJSON.pythonRepr(f)
        case .str(let s): Self.quote(s, ascii: ascii, into: &out)
        case .list(let items):
            out += "["
            for (offset, item) in items.enumerated() {
                if offset > 0 { out += compact ? "," : ", " }
                item.write(into: &out, sortKeys: sortKeys, compact: compact, ascii: ascii)
            }
            out += "]"
        case .dict(let d):
            out += "{"
            let keys = sortKeys ? d.keys.sorted(by: Self.codePointOrder) : d.keys
            for (offset, key) in keys.enumerated() {
                if offset > 0 { out += compact ? "," : ", " }
                Self.quote(key, ascii: ascii, into: &out)
                out += compact ? ":" : ": "
                d[key]!.write(into: &out, sortKeys: sortKeys, compact: compact, ascii: ascii)
            }
            out += "}"
        }
    }

    /// Python orders strings by code point.
    static func codePointOrder(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.map(\.value).lexicographicallyPrecedes(b.unicodeScalars.map(\.value))
    }

    private static func quote(_ value: String, ascii: Bool, into out: inout String) {
        func escape(_ unit: UInt32) {
            let hex = String(unit, radix: 16)
            out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
        }
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where scalar.value < 0x20: escape(scalar.value)
            case _ where ascii && scalar.value > 0x7E:
                if scalar.value > 0xFFFF {
                    let v = scalar.value - 0x10000
                    escape(0xD800 + (v >> 10))
                    escape(0xDC00 + (v & 0x3FF))
                } else {
                    escape(scalar.value)
                }
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}

/// An insertion-ordered dictionary, like Python's `dict`.
public struct PyDict: Equatable, Sendable {
    public private(set) var keys: [String] = []
    private var storage: [String: PyValue] = [:]

    public init() {}

    public init(_ pairs: [(String, PyValue)]) {
        for (key, value) in pairs { self[key] = value }
    }

    public subscript(key: String) -> PyValue? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    public func get(_ key: String, _ fallback: PyValue = .none) -> PyValue { storage[key] ?? fallback }
    public var isEmpty: Bool { keys.isEmpty }
    public var count: Int { keys.count }
    public var values: [PyValue] { keys.map { storage[$0]! } }
    public func contains(_ key: String) -> Bool { storage[key] != nil }

    /// `dict.update(other)`.
    public mutating func update(_ other: PyDict) {
        for key in other.keys { self[key] = other[key] }
    }

    public static func == (a: PyDict, b: PyDict) -> Bool { a.keys == b.keys && a.storage == b.storage }
}

extension PyValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                   ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .str(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .float(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: PyValue...) { self = .list(elements) }
    public init(nilLiteral: ()) { self = .none }
}

/// Python's `min(a, b)` and `max(a, b)`: the first argument wins ties, and the
/// winning object (int or float) is returned unchanged.
package func pyMin(_ a: PyValue, _ b: PyValue) -> PyValue { b.number! < a.number! ? b : a }
package func pyMax(_ a: PyValue, _ b: PyValue) -> PyValue { b.number! > a.number! ? b : a }
