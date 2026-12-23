import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// A picture's size in pixels as it is stored, without decoding it.
enum PictureSize {
    static func read(_ path: String) -> (Int, Int)? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
        #else
        return PictureHeader(path).map { ($0.width, $0.height) }
        #endif
    }
}

/// What the first bytes of a picture say, for the kinds that can be chosen as artwork.
struct PictureHeader: Equatable {
    enum Kind { case png, jpeg, webp, tiff }
    let kind: Kind, width: Int, height: Int

    init?(_ path: String) {
        guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? file.close() }
        func bytes(_ count: Int, at offset: Int) -> [UInt8]? {
            guard offset >= 0, (try? file.seek(toOffset: UInt64(offset))) != nil, let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        func big(_ b: ArraySlice<UInt8>) -> Int { b.reduce(0) { $0 << 8 | Int($1) } }
        func little(_ b: ArraySlice<UInt8>) -> Int { big(ArraySlice(b.reversed())) }
        guard let start = bytes(12, at: 0) else { return nil }
        let size: (Int, Int)?
        switch start {
        case _ where start.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]):
            kind = .png
            size = bytes(8, at: 16).map { (big($0[0..<4]), big($0[4..<8])) }
        case _ where start.starts(with: [0xFF, 0xD8]):
            kind = .jpeg
            size = Self.frame(bytes, big)
        case _ where start.starts(with: Array("RIFF".utf8)) && start[8...].elementsEqual("WEBP".utf8):
            kind = .webp
            size = bytes(30, at: 0).flatMap { b in
                switch String(decoding: b[12..<16], as: UTF8.self) {
                case "VP8X": (little(b[24..<27]) + 1, little(b[27..<30]) + 1)
                case "VP8L": b[20] == 0x2F ? (little(b[21..<25]) & 0x3FFF + 1, little(b[21..<25]) >> 14 & 0x3FFF + 1) : nil
                case "VP8 ": b[23..<26].elementsEqual([0x9D, 0x01, 0x2A]) ? (little(b[26..<28]) & 0x3FFF, little(b[28..<30]) & 0x3FFF) : nil
                default: nil
                }
            }
        case _ where start.starts(with: [0x49, 0x49, 0x2A, 0]) || start.starts(with: [0x4D, 0x4D, 0, 0x2A]):
            kind = .tiff
            let number = start[0] == 0x49 ? little : big
            size = Self.directory(at: number(start[4..<8]), bytes, number)
        default: return nil
        }
        guard let size, size.0 > 0, size.1 > 0 else { return nil }
        (width, height) = size
    }

    /// The frame header of a JPEG, after however many other segments.
    private static func frame(_ bytes: (Int, Int) -> [UInt8]?, _ big: (ArraySlice<UInt8>) -> Int) -> (Int, Int)? {
        var place = 2
        while let head = bytes(4, place) {
            guard head[0] == 0xFF else { return nil }
            switch head[1] {
            case 0xFF: place += 1                                       // padding
            case 0x01, 0xD0...0xD8: place += 2                          // these have no length
            case 0xD9, 0xDA: return nil
            case 0xC0...0xCF where ![0xC4, 0xC8, 0xCC].contains(head[1]):
                return bytes(9, place).map { (big($0[7..<9]), big($0[5..<7])) }
            default:
                let length = big(head[2..<4])
                guard length >= 2 else { return nil }
                place += 2 + length
            }
        }
        return nil
    }

    /// Tags 256 and 257 of a TIFF's first directory.
    private static func directory(at place: Int, _ bytes: (Int, Int) -> [UInt8]?, _ number: (ArraySlice<UInt8>) -> Int) -> (Int, Int)? {
        guard let count = bytes(2, place).map({ number($0[...]) }), let rows = bytes(count * 12, place + 2) else { return nil }
        func tag(_ wanted: Int) -> Int? {
            for row in stride(from: 0, to: rows.count, by: 12) where number(rows[row..<row + 2]) == wanted {
                return number(rows[row + 8..<row + (number(rows[row + 2..<row + 4]) == 3 ? 10 : 12)])
            }
            return nil
        }
        guard let width = tag(256), let height = tag(257) else { return nil }
        return (width, height)
    }
}
