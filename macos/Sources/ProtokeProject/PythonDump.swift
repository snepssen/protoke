import Foundation

extension OrderedJSON {
    /// `json.dumps(value, indent=…, sort_keys=…, ensure_ascii=…)`.
    public func dumped(indent: Int, sorted: Bool = false, ascii: Bool = true) -> String {
        var out = ""
        dump(into: &out, indent, 0, sorted, ascii)
        return out
    }

    private func dump(into out: inout String, _ indent: Int, _ depth: Int, _ sorted: Bool, _ ascii: Bool) {
        func line(_ depth: Int) { out += "\n" + String(repeating: " ", count: indent * depth) }
        switch self {
        case .array(let items) where !items.isEmpty:
            out += "["
            for (offset, item) in items.enumerated() {
                if offset > 0 { out += "," }
                line(depth + 1)
                item.dump(into: &out, indent, depth + 1, sorted, ascii)
            }
            line(depth)
            out += "]"
        case .object(let fields) where !fields.isEmpty:
            out += "{"
            let ordered = sorted ? fields.sorted { Self.precedes($0.0, $1.0) } : fields
            for (offset, (key, item)) in ordered.enumerated() {
                if offset > 0 { out += "," }
                line(depth + 1)
                OrderedJSON.string(key).dump(into: &out, indent, depth + 1, sorted, ascii)
                out += ": "
                item.dump(into: &out, indent, depth + 1, sorted, ascii)
            }
            line(depth)
            out += "}"
        default:
            let text = String(decoding: serialized(), as: UTF8.self)
            guard ascii else { out += text; return }
            for unit in text.utf16 {
                if unit < 0x7F { out.unicodeScalars.append(Unicode.Scalar(UInt8(unit))) } else { out += "\\u" + Self.hex(unit) }
            }
        }
    }

    private static func hex(_ unit: UInt16) -> String {
        let digits = String(unit, radix: 16)
        return String(repeating: "0", count: 4 - digits.count) + digits
    }

    /// Python orders text by code point; Swift does not.
    public static func precedes(_ a: String, _ b: String) -> Bool { a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) }
}
