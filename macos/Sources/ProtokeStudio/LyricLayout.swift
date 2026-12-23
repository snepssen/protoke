import Foundation
import ProtokeDirector
import ProtokeNumerics
import ProtokeProject

/// The size of a video and where its lyrics sit (`video_formats.py`).
public struct VideoFormat: Sendable {
    public let name: String, width: Int, height: Int, suffix: String
    let baseline: Int
    /// Characters in a line, then the size of the current and the other lines.
    let sizes: [String: (Int, Int, Int)]

    static let all = [
        VideoFormat(name: "landscape", width: 1920, height: 1080, suffix: "", baseline: 950,
                    sizes: ["big": (12, 108, 80), "default": (24, 72, 54), "dense": (36, 54, 42)]),
        VideoFormat(name: "portrait", width: 1080, height: 1920, suffix: "-short", baseline: 1450,
                    sizes: ["big": (10, 96, 72), "default": (18, 72, 54), "dense": (26, 54, 42)]),
    ]
    /// The small picture of a proof clip.
    static func proof(portrait: Bool) -> VideoFormat {
        VideoFormat(name: "proof", width: portrait ? 360 : 640, height: portrait ? 640 : 360, suffix: "", baseline: 0, sizes: [:])
    }
    public static func named(_ name: String) throws -> VideoFormat {
        guard let format = all.first(where: { $0.name == name }) else {
            throw TimingDraft.Failure("Unknown video format '\(name)'; choose \(all.map(\.name).joined(separator: ", "))")
        }
        return format
    }
}

/// A part of the picture, as shares of its width and height.
public struct Region: Equatable, Sendable {
    public let x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
    init?(_ value: PyValue?) {
        guard let row = value?.listValue?.compactMap(\.number), row.count == 4 else { return nil }
        self.init(x: row[0], y: row[1], width: row[2], height: row[3])
    }
}

/// Reading lines and their sizes, the same for the player and the renderer (`lyrics_engine.py`).
struct LyricLayout {
    var lines: [[Int]]
    var mode: String
    var activeSize, inactiveSize, gap: Int

    typealias Measure = @Sendable (String) -> Double
    static let length: Measure = { Double($0.scalarCount) }

    /// Approximate em width without shaping the text here.
    static func readingWidth(_ text: String) -> Double {
        var width = 0.0
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark, .format: continue
            default: break
            }
            if EastAsianWidth.isWide(scalar) { width += 1.03 }
            else if scalar.isPythonSpace || "ijlI!.,'’|:".unicodeScalars.contains(scalar) { width += 0.34 }
            else if "MmWw@".unicodeScalars.contains(scalar) { width += 0.94 }
            else if scalar.properties.isUppercase { width += 0.75 }
            else { width += 0.64 }
        }
        return width
    }

    private static func joined(_ words: [Word], _ line: some Sequence<Int>) -> String { line.map { words[$0].text }.joined(separator: " ") }

    /// Starts a line after a pause, or when the next word would not fit.
    static func group(_ words: [Word], _ order: [Int], maxChars: Double = 34, maxWords: Int = 8, gapBreak: Double = 1.2, measure: Measure = length) -> [[Int]] {
        var lines: [[Int]] = [], current: [Int] = []
        for index in order {
            if let last = current.last {
                let pause = words[index].start - words[last].end
                if pause > gapBreak || measure(joined(words, current) + " " + words[index].text) > maxChars || current.count >= maxWords {
                    lines.append(current)
                    current = []
                }
            }
            current.append(index)
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// Splits one lyric line into balanced parts that fit.
    static func wrap(_ words: [Word], _ line: [Int], maxChars: Double, maxWords: Int, measure: Measure) -> [[Int]] {
        var chunks: [[Int]] = [], current: [Int] = []
        for index in line {
            if !current.isEmpty, measure(joined(words, current) + " " + words[index].text) > maxChars || current.count >= maxWords {
                chunks.append(current)
                current = []
            }
            current.append(index)
        }
        if !current.isEmpty { chunks.append(current) }
        // Avoid a one- or two-word orphan when the part before has room to share.
        if chunks.count > 1 {
            let tail = chunks.count - 1
            while chunks[tail].count < 3, chunks[tail - 1].count > 3 {
                let candidate = [chunks[tail - 1].last!] + chunks[tail]
                if candidate.count > maxWords || measure(joined(words, candidate)) > maxChars { break }
                chunks[tail].insert(chunks[tail - 1].removeLast(), at: 0)
            }
        }
        return chunks
    }

    private static func sizeMode(lengths: [Int]) -> String {
        let median = lengths.sorted()[lengths.count / 2]
        return median <= 14 ? "big" : median >= 30 ? "dense" : "default"
    }

    static func make(_ timeline: Timeline, sizeMode: String, spacing: String, smart: Bool, gapBreak: Double, format: VideoFormat,
                     region: Region? = nil, karaoke: Bool = false) -> LyricLayout {
        let words = timeline.words, preset = timeline.lines.flatMap { $0.isEmpty ? nil : $0 }
        var mode = sizeMode
        if smart {
            let phrases = preset ?? group(words, Array(words.indices), maxChars: 9999, maxWords: 999, gapBreak: gapBreak)
            mode = phrases.isEmpty ? "default" : Self.sizeMode(lengths: phrases.map { joined(words, $0).scalarCount })
        }
        let (characters, large, small) = format.sizes[mode] ?? format.sizes["default"]!
        var maxChars = Double(characters), active = large, inactive = small, measure = length
        if let region, karaoke {
            measure = { readingWidth($0) }
            let pixels = Double(format.width) * region.width * 0.94
            // Fit phrases by wrapping. An unusually long unsplittable token still
            // has to fit the safe width without changing its timing.
            let longest = words.map { measure($0.text) }.max() ?? 1
            active = pyRoundInt(pyMin(Double(active), pixels / pyMax(1, longest)))
            inactive = active
            maxChars = pixels / Double(max(1, active))
        } else if let region {
            let width = Double(format.width), height = Double(format.height), pixels = width * region.width * 0.94
            maxChars = Double(max(11, min(characters, pyRoundInt(pixels / (Double(active) * 0.63)))))
            let longest = Double(words.map { $0.text.unicodeScalars.reduce(0) { $0 + (EastAsianWidth.isWide($1) ? 2 : 1) } }.max() ?? 1)
            active = pyRoundInt(pyMin(pyMin(Double(active), height * region.height / 3.5),
                                      pyMax(pyMin(width, height) * 0.031, pixels / (longest <= maxChars ? maxChars : longest) * 1.56)))
            inactive = active
        }
        let gap = pyRoundInt(Double(active) * (["tight": 0.95, "normal": 1.25, "wide": 1.6][spacing] ?? 0.95))
        let maxWords = mode == "big" ? 3 : 8
        let lines = preset.map { $0.flatMap { wrap(words, $0, maxChars: maxChars, maxWords: maxWords, measure: measure) } }
            ?? group(words, Array(words.indices), maxChars: maxChars, maxWords: maxWords, gapBreak: gapBreak, measure: measure)
        return LyricLayout(lines: lines, mode: mode, activeSize: active, inactiveSize: inactive, gap: gap)
    }

    static func baseline(_ format: VideoFormat, activeSize: Int, waveform: String) -> Int {
        guard waveform == "center" || waveform == "bottom" else { return format.baseline }
        let height = Double(format.height), top = 0.935 * height - 0.105 * Double(min(format.width, format.height))
        return min(format.baseline, pyRoundInt(top - Double(activeSize) * 0.55 - height * 0.012))
    }
}

extension Unicode.Scalar {
    /// `str.isspace()`.
    var isPythonSpace: Bool {
        switch value {
        case 0x09...0x0D, 0x1C...0x20, 0x85, 0x2028, 0x2029: true
        default: properties.generalCategory == .spaceSeparator
        }
    }
}

extension String {
    /// `str.strip()`.
    var stripped: String {
        let scalars = Array(unicodeScalars)
        guard let first = scalars.firstIndex(where: { !$0.isPythonSpace }), let last = scalars.lastIndex(where: { !$0.isPythonSpace }) else { return "" }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[first...last])
        return String(view)
    }
}

/// Any transcript Protoke reads: its own corrected lines, MacWhisper's or Whisper's.
enum Transcript {
    static func load(_ path: String) throws -> Timeline { try read(PyValue.parse(Data(contentsOf: URL(fileURLWithPath: path)))) }

    static func read(_ data: PyValue) throws -> Timeline {
        let damaged = TimingDraft.Failure("Unrecognised transcript JSON structure")
        if let lines = data["lines"]?.listValue {
            return Timeline(lines.compactMap { $0["words"]?.listValue?.compactMap(\.dictValue) }.filter { !$0.isEmpty })
        }
        var words: [Word] = []
        func add(_ text: PyValue?, _ start: Double?, _ end: Double?) throws {
            guard let start, let end else { throw damaged }
            guard let text = text?.string?.stripped, !text.isEmpty else { return }
            words.append(PyDict([("text", .str(text)), ("start", .float(min(start, end))), ("end", .float(max(start, end)))]))
        }
        func seconds(_ value: PyValue?) -> Double? { value.map { $0.number ?? $0.string.flatMap { Double($0.stripped) } } ?? 0 }
        if let segments = data["segments"]?.listValue {
            for segment in segments {
                let parts = segment["words"]?.listValue ?? []
                for word in parts { try add(word["word"] ?? word["text"], seconds(word["start"]), seconds(word["end"])) }
                if parts.isEmpty { try add(segment["text"], seconds(segment["start"]), seconds(segment["end"])) }
            }
        } else if let entries = data.listValue {
            for entry in entries {
                let text = entry["text"] ?? entry["word"]
                guard let stamp = entry["timestamp"]?.string else { try add(text, seconds(entry["start"]), seconds(entry["end"])); continue }
                guard let split = stamp.range(of: stamp.contains("-->") ? "-->" : "-") else { throw damaged }
                try add(text, clock(String(stamp[..<split.lowerBound])), clock(String(stamp[split.upperBound...])))
            }
        } else { throw damaged }
        return Timeline(words: words.stablySorted { $0.start < $1.start }, lines: nil)
    }

    /// `MM:SS.mmm` or `HH:MM:SS.mmm`.
    static func clock(_ text: String) -> Double? {
        let parts = text.stripped.split(separator: ":", omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: ",", with: ".").stripped }
        guard let seconds = parts.last.flatMap(Double.init) else { return nil }
        switch parts.count {
        case 3: guard let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }; return Double(h * 3600 + m * 60) + seconds
        case 2: guard let m = Int(parts[0]) else { return nil }; return Double(m * 60) + seconds
        default: return Double(parts[0])
        }
    }
}
