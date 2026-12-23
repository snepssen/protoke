import Foundation

/// A WAV file with one or two channels, read without the system's decoders: the
/// only format Protoke reads itself on Linux and Windows. FFmpeg reads the rest.
struct WaveFile {
    let rate: Int, frames: Int, count: Int
    /// The width of its integers, or nil for floats.
    let integerBits: Int?
    private let data: Data
    private let start: Int, bytes: Int

    init(_ url: URL) throws {
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw AudioError("\(name) cannot be read.") }
        func number(_ offset: Int, _ width: Int) -> Int { (0..<width).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << (8 * $1) } }
        func mark(_ offset: Int) -> String { String(decoding: data[(data.startIndex + offset)..<(data.startIndex + offset + 4)], as: UTF8.self) }
        guard data.count >= 12, mark(0) == "RIFF", mark(8) == "WAVE" else { throw AudioError("\(name) is not a WAV file.") }
        var place = 12, format: (code: Int, channels: Int, rate: Int, align: Int, bits: Int)?, samples: (start: Int, size: Int)?
        while samples == nil, place + 8 <= data.count {
            let kind = mark(place), body = place + 8, size = number(place + 4, 4), held = min(size, data.count - body)
            if kind == "fmt ", held >= 16 {
                var code = number(body, 2)
                // The extensible form names the real format in the first bytes of an identifier.
                if code == 0xFFFE, held >= 26 { code = number(body + 24, 2) }
                format = (code, number(body + 2, 2), number(body + 4, 4), number(body + 12, 2), number(body + 14, 2))
            }
            // A recorder that was interrupted leaves a size that is too large.
            if kind == "data" { samples = (body, held) }
            place = body + size + size % 2
        }
        guard let format, let samples else { throw AudioError("\(name) holds no audio.") }
        let whole = format.code == 1 && [8, 16, 24, 32].contains(format.bits), real = format.code == 3 && [32, 64].contains(format.bits)
        guard whole || real, (1...2).contains(format.channels), (8_000...384_000).contains(format.rate), format.align == format.channels * format.bits / 8 else {
            throw AudioError("\(name) has \(format.channels) channels at \(format.rate) Hz in a form that is not read here.")
        }
        (rate, count, bytes, start) = (format.rate, format.channels, format.bits / 8, samples.start)
        frames = samples.size / format.align
        integerBits = whole ? format.bits : nil
        self.data = data
    }

    func channels(first wanted: Int = .max) -> [[Float]] {
        let taken = min(frames, wanted), step = bytes * count
        return data.withUnsafeBytes { raw in
            (0..<count).map { channel in
                (0..<taken).map { frame in
                    let place = start + frame * step + channel * bytes
                    func word<T: FixedWidthInteger>(_ type: T.Type) -> T { T(littleEndian: raw.loadUnaligned(fromByteOffset: place, as: type)) }
                    switch (integerBits, bytes) {
                    case (nil, 4): return Float(bitPattern: word(UInt32.self))
                    case (nil, _): return Float(Double(bitPattern: word(UInt64.self)))
                    case (_, 1): return (Float(raw[place]) - 128) / 128
                    case (_, 2): return Float(word(Int16.self)) / 32_768
                    case (_, 3):
                        let value = Int32(raw[place]) | Int32(raw[place + 1]) << 8 | Int32(Int8(bitPattern: raw[place + 2])) << 16
                        return Float(value) / 8_388_608
                    default: return Float(word(Int32.self)) / 2_147_483_648
                    }
                }
            }
        }
    }
}
