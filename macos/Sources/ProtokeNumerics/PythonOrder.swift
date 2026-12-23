import Foundation

// Python's comparisons, which keep the first operand on a tie.
package func pyMax(_ a: Double, _ b: Double) -> Double { b > a ? b : a }
package func pyMin(_ a: Double, _ b: Double) -> Double { b < a ? b : a }
package func clamp(_ value: Double, _ low: Double = 0, _ high: Double = 1) -> Double { pyMin(high, pyMax(low, value)) }

package func bisectRight(_ values: [Double], _ x: Double) -> Int {
    var low = 0, high = values.count
    while low < high { let mid = (low + high) / 2; if x < values[mid] { high = mid } else { low = mid + 1 } }
    return low
}

package func bisectLeft(_ values: [Double], _ x: Double) -> Int {
    var low = 0, high = values.count
    while low < high { let mid = (low + high) / 2; if values[mid] < x { low = mid + 1 } else { high = mid } }
    return low
}

/// Python's `round(x)` as a float: ties to even.
package func even(_ x: Double) -> Double { x.rounded(.toNearestOrEven) }

extension Array {
    /// Python's stable sort.
    package func stablySorted(_ before: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { before($0.element, $1.element) || (!before($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
    }
}

/// An array of doubles sent as base64 little-endian bytes.
package struct Packed: Decodable {
    package let values: [Double]
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer(), data = try container.decode(Data.self)
        guard data.count % 8 == 0 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "A packed array is incomplete.")
        }
        values = data.withUnsafeBytes { raw in
            (0..<data.count / 8).map { Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self))) }
        }
    }
    package static func text(_ values: [Double]) -> String {
        values.map(\.bitPattern.littleEndian).withUnsafeBytes { Data($0) }.base64EncodedString()
    }
}
