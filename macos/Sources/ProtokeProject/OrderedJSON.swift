import Foundation

/// JSON that keeps object key order and number spelling, so a document the
/// Python studio wrote can be read, edited and written back unchanged.
///
/// The writer matches Python's `json.dump(value, ensure_ascii=False)` with its
/// default separators, which is how every Protoke sidecar and project manifest
/// is written. Numbers keep the literal text they were read with; new numbers
/// are spelled as Python's `repr` would spell them.
public enum OrderedJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([OrderedJSON])
    case object([(String, OrderedJSON)])

    public static func == (lhs: OrderedJSON, rhs: OrderedJSON) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case let (.bool(a), .bool(b)): a == b
        case let (.number(a), .number(b)): a == b
        case let (.string(a), .string(b)): a == b
        case let (.array(a), .array(b)): a == b
        case let (.object(a), .object(b)): a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: false
        }
    }

    public struct Failure: LocalizedError, Sendable {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // MARK: Access

    public subscript(key: String) -> OrderedJSON? {
        guard case .object(let fields) = self else { return nil }
        // Python keeps the last value of a repeated key, so the parser does too.
        return fields.last(where: { $0.0 == key })?.1
    }
    public var fields: [(String, OrderedJSON)]? { if case .object(let value) = self { value } else { nil } }
    public var items: [OrderedJSON]? { if case .array(let value) = self { value } else { nil } }
    public var text: String? { if case .string(let value) = self { value } else { nil } }
    public var flag: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var double: Double? {
        guard case .number(let literal) = self else { return nil }
        switch literal {
        case "NaN": return .nan
        case "Infinity": return .infinity
        case "-Infinity": return -.infinity
        default: return Double(literal)
        }
    }
    public var keys: [String] { fields?.map(\.0) ?? [] }

    /// Python's truthiness, for `bool(settings.get("face"))`.
    public var truthy: Bool {
        switch self {
        case .null: false
        case .bool(let value): value
        case .number: (double ?? 0) != 0
        case .string(let value): !value.isEmpty
        case .array(let value): !value.isEmpty
        case .object(let value): !value.isEmpty
        }
    }

    public static func integer(_ value: Int) -> OrderedJSON { .number(String(value)) }
    public static func double(_ value: Double) -> OrderedJSON { .number(pythonRepr(value)) }

    /// Python's `repr(float)`: shortest round-trip digits, exponent below 1e-4 or from 1e16.
    public static func pythonRepr(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        if value == 0 { return value.sign == .minus ? "-0.0" : "0.0" }
        // Swift's description is also the shortest round-trip spelling; only the
        // switch to and the spelling of the exponent differ.
        let swift = "\(value)"
        // Swift writes fixed notation only inside Python's fixed range
        // (1e-4 ≤ |x| < 1e16), with the same digits and ".0" for integers.
        if !swift.utf8.contains(UInt8(ascii: "e")) { return swift }
        var mantissa = swift, exponent = 0
        if let e = swift.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = String(swift[..<e])
            exponent = Int(swift[swift.index(after: e)...])!
        }
        let negative = mantissa.hasPrefix("-")
        if negative { mantissa.removeFirst() }
        var digits = mantissa.replacingOccurrences(of: ".", with: "")
        let point = (mantissa.firstIndex(of: ".").map { mantissa.distance(from: mantissa.startIndex, to: $0) } ?? mantissa.count) + exponent
        // Normalise to significant digits and the decimal exponent of the first digit.
        var leading = 0
        while digits.count > 1, digits.first == "0" { digits.removeFirst(); leading += 1 }
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        let decimal = point - leading - 1
        var out: String
        if decimal < -4 || decimal >= 16 {
            out = String(digits.first!)
            if digits.count > 1 { out += "." + digits.dropFirst() }
            out += "e" + (decimal < 0 ? "-" : "+") + (abs(decimal) < 10 ? "0" : "") + String(abs(decimal))
        } else if decimal < 0 {
            out = "0." + String(repeating: "0", count: -decimal - 1) + digits
        } else if digits.count <= decimal + 1 {
            out = digits + String(repeating: "0", count: decimal + 1 - digits.count) + ".0"
        } else {
            let split = digits.index(digits.startIndex, offsetBy: decimal + 1)
            out = digits[..<split] + "." + digits[split...]
        }
        return (negative ? "-" : "") + out
    }

    // MARK: Parse

    public static func parse(_ data: Data) throws -> OrderedJSON {
        var parser = Parser(bytes: [UInt8](data))
        parser.skipSpace()
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.index == parser.bytes.count else { throw Failure("Extra data after the JSON document.") }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func expect(_ word: String) throws {
            let utf8 = Array(word.utf8)
            guard index + utf8.count <= bytes.count, Array(bytes[index..<index + utf8.count]) == utf8 else {
                throw Failure("Invalid JSON at byte \(index).")
            }
            index += utf8.count
        }

        mutating func value(depth: Int) throws -> OrderedJSON {
            guard depth < 512 else { throw Failure("JSON nesting is too deep.") }
            guard index < bytes.count else { throw Failure("Unexpected end of JSON.") }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                index += 1
                var fields: [(String, OrderedJSON)] = []
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(fields) }
                while true {
                    skipSpace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw Failure("Expected a property name at byte \(index).") }
                    let key = try string()
                    skipSpace()
                    try expect(":")
                    skipSpace()
                    let item = try value(depth: depth + 1)
                    // A repeated key keeps its first position and its last value, as in a Python dict.
                    // Two spellings of one accent are two keys there, though equal Swift strings.
                    if let at = fields.firstIndex(where: { $0.0.utf8.elementsEqual(key.utf8) }) { fields[at].1 = item } else { fields.append((key, item)) }
                    skipSpace()
                    guard index < bytes.count else { throw Failure("Unexpected end of JSON.") }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    try expect("}")
                    return .object(fields)
                }
            case UInt8(ascii: "["):
                index += 1
                var items: [OrderedJSON] = []
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
                while true {
                    skipSpace()
                    items.append(try value(depth: depth + 1))
                    skipSpace()
                    guard index < bytes.count else { throw Failure("Unexpected end of JSON.") }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    try expect("]")
                    return .array(items)
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            case UInt8(ascii: "N"): try expect("NaN"); return .number("NaN")
            case UInt8(ascii: "I"): try expect("Infinity"); return .number("Infinity")
            default: return try number()
            }
        }

        mutating func number() throws -> OrderedJSON {
            let start = index
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") {
                index += 1
                if index < bytes.count, bytes[index] == UInt8(ascii: "I") { try expect("Infinity"); return .number("-Infinity") }
            }
            func digits() -> Int { let from = index; while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }; return index - from }
            guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else { throw Failure("Invalid JSON at byte \(start).") }
            if bytes[index] == 0x30 { index += 1 } else { _ = digits() }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                guard digits() > 0 else { throw Failure("Invalid number at byte \(start).") }
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
                index += 1
                if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
                guard digits() > 0 else { throw Failure("Invalid number at byte \(start).") }
            }
            return .number(String(decoding: bytes[start..<index], as: UTF8.self))
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count, let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
                throw Failure("Invalid \\u escape at byte \(index).")
            }
            index += 4
            return value
        }

        mutating func string() throws -> String {
            index += 1
            var out = [UInt8]()
            while true {
                guard index < bytes.count else { throw Failure("Unterminated string.") }
                let byte = bytes[index]
                index += 1
                if byte == UInt8(ascii: "\"") { break }
                if byte < 0x20 { throw Failure("Invalid control character at byte \(index - 1).") }
                guard byte == UInt8(ascii: "\\") else { out.append(byte); continue }
                guard index < bytes.count else { throw Failure("Unterminated string.") }
                let escape = bytes[index]
                index += 1
                switch escape {
                case UInt8(ascii: "\""): out.append(0x22)
                case UInt8(ascii: "\\"): out.append(0x5C)
                case UInt8(ascii: "/"): out.append(0x2F)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var scalar = try hex4()
                    if (0xD800...0xDBFF).contains(scalar), index + 6 <= bytes.count,
                       bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                        let save = index
                        index += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) {
                            scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                        } else {
                            index = save
                        }
                    }
                    // A lone surrogate cannot be held in a Swift string; it becomes U+FFFD.
                    let character = Unicode.Scalar(scalar) ?? "\u{FFFD}"
                    out.append(contentsOf: Array(String(character).utf8))
                default: throw Failure("Invalid escape at byte \(index - 1).")
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    // MARK: Write

    /// The bytes Python's `json.dump(value, handle, ensure_ascii=False)` writes.
    public func serialized() -> Data {
        var out = ""
        write(into: &out)
        return Data(out.utf8)
    }

    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let literal): out += literal
        case .string(let value): Self.quote(value, into: &out)
        case .array(let items):
            out += "["
            for (offset, item) in items.enumerated() {
                if offset > 0 { out += ", " }
                item.write(into: &out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            for (offset, (key, item)) in fields.enumerated() {
                if offset > 0 { out += ", " }
                Self.quote(key, into: &out)
                out += ": "
                item.write(into: &out)
            }
            out += "}"
        }
    }

    private static func quote(_ value: String, into out: inout String) {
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
            case _ where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}
