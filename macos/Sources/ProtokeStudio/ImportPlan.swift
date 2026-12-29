import Foundation
import ProtokeAudio
import ProtokeProject

/// What chosen files are, before anything becomes a song: which belong together, and which part each one plays.
///
/// Names are only a proposal. Whoever imports sees it, corrects it, and answers what the names leave open.
/// A collection of stems never turns into several songs, nor several songs into one, without that answer.
public struct ImportPlan: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case single, batch }
    public enum Source: String, Codable, Sendable, CaseIterable { case master, stems }
    /// What the names alone cannot decide.
    public enum Question: String, Codable, Sendable {
        /// Files for one song that look like several.
        case severalSongs
        /// Files for songs that look like the stems of fewer.
        case stems
    }
    public struct File: Codable, Sendable, Equatable, Identifiable {
        public let path: String
        public var song: String
        /// "master", a stem's role, "" when it is not known, or "none" to leave the file out.
        public var role: String
        /// Found beside the chosen files, not chosen.
        public var isFound = false
        public var seconds: Double?
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
    }

    public var mode: Mode, source: Source
    public var files: [File] = []
    public var question: Question?

    /// Roles in the order a menu lists them.
    public static let roles: [(id: String, title: String)] = [
        ("master", "Master"), ("vocals", "Lead vocals"), ("backing-vocals", "Backing vocals"), ("accompaniment", "Instrumental"), ("drums", "Drums"), ("percussion", "Percussion"),
        ("bass", "Bass"), ("guitar", "Guitar"), ("piano", "Piano"), ("keyboards", "Keyboard"), ("synth", "Synth"), ("strings", "Strings"), ("brass", "Brass"),
        ("instrument", "Other instrument"), ("effects", "Effects"), ("none", "Leave out"),
    ]
    public static func title(_ role: String) -> String { roles.first { $0.id == role }?.title ?? "Not assigned" }

    public var songs: [String] {
        var seen: Set<String> = []
        return files.filter { $0.role != "none" }.map(\.song).filter { seen.insert($0).inserted }
    }
    public func files(of song: String) -> [File] { files.filter { $0.song == song } }

    // MARK: Reading names

    /// What a file's name may call a part, beside the names a stem folder is searched for.
    private static let words: [(String, String)] = StemSources.roles.flatMap { role, names in names.map { ($0, role) } } + [
        ("vox", "vocals"), ("lead vox", "vocals"), ("voice", "vocals"), ("acapella", "vocals"), ("a capella", "vocals"), ("lead", "vocals"),
        ("backing vox", "backing-vocals"), ("bvs", "backing-vocals"), ("bgv", "backing-vocals"), ("harmony", "backing-vocals"), ("harmonies", "backing-vocals"), ("background vocals", "backing-vocals"),
        ("kick", "drums"), ("snare", "drums"), ("hi hat", "drums"), ("hihat", "drums"), ("toms", "drums"), ("cymbals", "drums"), ("overheads", "drums"), ("bass guitar", "bass"), ("sub bass", "bass"),
        ("lead guitar", "guitar"), ("rhythm guitar", "guitar"), ("organ", "keyboards"), ("pad", "synth"), ("pads", "synth"), ("arp", "synth"),
        ("violin", "strings"), ("cello", "strings"), ("trumpet", "brass"), ("sax", "brass"), ("saxophone", "brass"), ("flute", "instrument"),
        ("inst", "accompaniment"), ("no vocal", "accompaniment"),
        ("master", "master"), ("mix", "master"), ("full mix", "master"), ("mixdown", "master"), ("reference", "master"), ("full song", "master"),
    ]
    private static let pattern: NSRegularExpression = {
        let names = words.map(\.0).sorted { $0.count > $1.count }.map { $0.replacingOccurrences(of: " ", with: "[ _-]+") }.joined(separator: "|")
        return try! NSRegularExpression(pattern: "^(?:(.*?)[ _.–—-]*[\\[({ _.–—-])??[ _]*(\(names))(?:[ _-]*\\d{1,2})?[ _]*[\\])}]?$", options: .caseInsensitive)
    }()
    static func label(_ text: String) -> String { StemSources.label(text) }

    /// A file's name taken apart: the song's name, "" when the name does not say, and the part.
    static func read(_ path: String) -> (song: String, role: String?) {
        let name = PythonText.splitExtension((path as NSString).lastPathComponent).stem as NSString
        guard let found = pattern.firstMatch(in: name as String, range: NSRange(location: 0, length: name.length)) else { return (name as String, nil) }
        let role = label(name.substring(with: found.range(at: 2)))
        let before = found.range(at: 1).location == NSNotFound ? "" : name.substring(with: found.range(at: 1))
        let song = before.trimmingCharacters(in: CharacterSet(charactersIn: " _.-–—([{"))
        return (PythonText.isDigits(song[...]) ? "" : song, words.first { $0.0 == role }?.1)
    }

    /// The song a stem folder is named after.
    private static func isStemFolder(_ name: String) -> Bool { label(name) == "stems" || label(name).hasSuffix(" stems") }
    private static func song(ofFolder folder: String) -> String {
        let name = (folder as NSString).lastPathComponent
        if label(name) == "stems" { return ((folder as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        return name.replacingOccurrences(of: "[ _-]*[(\\[]?stems[)\\]]?$", with: "", options: [.regularExpression, .caseInsensitive])
    }
    private static func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    // MARK: Making a plan

    /// - paths: audio files, and folders. A folder for one song is not searched deeper than itself.
    init(_ paths: [String], mode: Mode, source: Source, ffprobe: String?) throws {
        (self.mode, self.source) = (mode, source)
        var chosen: [String] = []
        for path in paths {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { throw PreparedState.Unsupported("No such file or folder: \(path)") }
            if isFolder.boolValue {
                let inside = TrackDiscovery.scanAudioTree(path)
                chosen += mode == .batch ? inside : inside.filter { Self.folder($0) == path }
            } else if TrackDiscovery.hasExtension(path, TrackDiscovery.audioExtensions) { chosen.append(path) }
        }
        var seen: Set<String> = []
        chosen = chosen.filter { seen.insert(ProjectManifest.realPath($0)).inserted }
        guard !chosen.isEmpty else { throw PreparedState.Unsupported("No supported audio files.") }
        let parts = Self.parts(chosen)
        if source == .stems {
            files = Self.grouped(parts)
            if mode == .single, songs.count > 1 { question = .severalSongs }
            findMasters()
        } else {
            files = Self.separate(chosen)
            // Two different parts of one song in the same selection are stems, whatever was asked for.
            let kinds = Dictionary(grouping: parts.filter { $0.role != nil && $0.role != "master" }, by: { Self.label($0.song) }).mapValues { Set($0.map(\.role)).count }
            if kinds.values.contains(where: { $0 > 1 }) { question = .stems } else if mode == .single, chosen.count > 1 { question = .severalSongs }
        }
        measure(ffprobe)
    }

    private typealias Part = (path: String, song: String, role: String?)

    private static func parts(_ paths: [String]) -> [Part] {
        var parts = paths.map { path -> Part in let (song, role) = read(path); return (path, song.isEmpty ? self.song(ofFolder: folder(path)) : song, role) }
        // A song may be called after an instrument. The file whose whole name other files start with is the song itself.
        let whole = paths.map { PythonText.splitExtension(($0 as NSString).lastPathComponent).stem }
        for i in parts.indices {
            let name = label(whole[i])
            if parts.indices.contains(where: { $0 != i && parts[$0].role != nil && label(parts[$0].song) == name }) { parts[i] = (paths[i], whole[i], "master") }
        }
        return parts
    }

    private static func separate(_ paths: [String]) -> [File] {
        var names: [String: Int] = [:]
        return paths.map { path in
            let name = PythonText.splitExtension((path as NSString).lastPathComponent).stem
            names[name, default: 0] += 1
            return File(path: path, song: names[name] == 1 ? name : "\(name) (\((folder(path) as NSString).lastPathComponent))", role: "master")
        }
    }

    private static func grouped(_ parts: [Part]) -> [File] {
        var names: [String: String] = [:], files: [File] = []
        // One song may have its stems in two places, but two folders with the same parts are two songs.
        let byName = Dictionary(grouping: parts, by: { label($0.song) })
        let split = Set(byName.filter { _, rows in
            let places = Dictionary(grouping: rows, by: { folder($0.path) }).values.map { Set($0.compactMap(\.role)) }
            return places.count > 1 && places.indices.contains { i in places.indices.contains { $0 > i && !places[i].isDisjoint(with: places[$0]) } }
        }.keys)
        for part in parts {
            let name = label(part.song), key = split.contains(name) ? "\(name)\n\(folder(part.path))" : name
            let song = names[key] ?? (split.contains(name) ? "\(part.song) (\((folder(part.path) as NSString).lastPathComponent))" : part.song)
            names[key] = song
            files.append(File(path: part.path, song: song, role: part.role ?? ""))
        }
        return files
    }

    /// A song without a master may have one beside its stems, or beside their folder.
    private mutating func findMasters() {
        guard question == nil else { return }
        for song in songs where !files.contains(where: { $0.song == song && $0.role == "master" }) {
            var places = files(of: song).map { Self.folder($0.path) }
            places += places.filter { Self.isStemFolder(($0 as NSString).lastPathComponent) }.map(Self.folder)
            var found: [String] = [], seen: Set<String> = []
            for place in places where seen.insert(place).inserted {
                found += TrackDiscovery.sortedEntries(place).map { TrackDiscovery.join(place, $0) }.filter { path in
                    TrackDiscovery.isFile(path) && TrackDiscovery.hasExtension(path, TrackDiscovery.audioExtensions) && Self.label(PythonText.splitExtension((path as NSString).lastPathComponent).stem) == Self.label(song)
                        && !files.contains { $0.path == path }
                }
            }
            if found.count == 1 { files.insert(File(path: found[0], song: song, role: "master", isFound: true), at: files.firstIndex { $0.song == song }!) }
        }
    }

    private mutating func measure(_ ffprobe: String?) {
        for i in files.indices where files[i].seconds == nil { files[i].seconds = (try? StemSources.probe(files[i].path, ffprobe)).map { Double($0.duration) / 1e6 } }
    }

    // MARK: Answers and corrections

    /// - together: the files are one song, or its stems. Otherwise each stays a song of its own.
    mutating func answer(together: Bool, ffprobe: String?) {
        let paths = files.filter { !$0.isFound }.map(\.path)
        switch (question, together) {
        case (.severalSongs, true):
            let name = Dictionary(grouping: files, by: \.song).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }!.key
            for i in files.indices { files[i].song = name }
            source = .stems
        case (.severalSongs, false): mode = .batch
        case (.stems, true):
            source = .stems
            files = Self.grouped(Self.parts(paths))
            // Whole songs among the stems stay songs.
            for i in files.indices where files[i].role.isEmpty && self.files(of: files[i].song).count == 1 { files[i].role = "master" }
            if mode == .single, songs.count > 1 { mode = .batch }
        case (.stems, false): mode = .batch
        case (nil, _): return
        }
        question = nil
        if source == .stems { findMasters() }
        measure(ffprobe)
    }

    /// More files for the same import. What was settled for the others stays.
    mutating func add(_ paths: [String], ffprobe: String?) throws {
        let more = try ImportPlan(paths, mode: mode, source: source, ffprobe: ffprobe).files.filter { file in !files.contains { $0.path == file.path } }
        let only = mode == .single && songs.count == 1 ? songs[0] : nil
        files += more.map { file in
            var file = file
            if let only { file.song = only } else if let same = songs.first(where: { Self.label($0) == Self.label(file.song) }) { file.song = same }
            return file
        }
        if source == .master, mode == .single, files.count > 1 { question = .severalSongs }
    }

    public mutating func assign(_ path: String, role: String) { if let i = files.firstIndex(where: { $0.path == path }) { files[i].role = role } }
    public mutating func move(_ path: String, to song: String) { if let i = files.firstIndex(where: { $0.path == path }) { files[i].song = song } }

    /// What has to be settled before importing.
    public var problems: [String] {
        if question != nil { return [] }
        var found: [String] = []
        for file in files where file.role.isEmpty { found.append("Choose what \(file.name) is.") }
        for song in songs {
            let roles = files(of: song).map(\.role)
            if roles.count(where: { $0 == "master" }) > 1 { found.append("\(song) has more than one master.") }
            if roles.count(where: { $0 == "vocals" }) > 1 { found.append("\(song) has more than one lead vocal. Set the others to Backing vocals.") }
        }
        if songs.isEmpty { found.append("Every file is left out.") }
        return found
    }
    public var canImport: Bool { question == nil && problems.isEmpty }

    /// What importing one song will do that is worth knowing.
    public func notes(_ song: String) -> [String] {
        let parts = files(of: song).filter { !["none", ""].contains($0.role) }, master = parts.first { $0.role == "master" }, stems = parts.filter { $0.role != "master" }
        guard !stems.isEmpty else { return [] }
        var notes: [String] = []
        if master == nil { notes.append("No master: Protoke mixes these stems into “\(Self.mixName(song)).wav”.") }
        if !stems.contains(where: { $0.role == "vocals" }) { notes.append("No lead vocals: the voice is found in the \(master == nil ? "mix" : "master").") }
        guard let whole = (master ?? stems.max { ($0.seconds ?? 0) < ($1.seconds ?? 0) })?.seconds else { return notes }
        for file in stems { if let length = file.seconds, abs(length - whole) > Self.tolerance(whole) {
            notes.append("\(file.name) is \(String(format: "%.1f", abs(length - whole))) s \(length < whole ? "shorter" : "longer") than the \(master == nil ? "longest stem" : "master").")
        } }
        return notes
    }
    static func tolerance(_ seconds: Double) -> Double { max(0.12, min(2, seconds / 100)) }
    static func mixName(_ song: String) -> String { song.replacingOccurrences(of: "/", with: "-") }

    // MARK: Songs

    public struct Song: Sendable {
        public struct Stem: Sendable { public let id, role, path: String, offset: Int, isAligned: Bool }
        public let audio: String, stems: [Stem], notes: [String]
        /// Folders that may hold this song's artwork and lyrics.
        public let folders: [String]
        public var vocals: String? { stems.first { $0.role == "vocals" }?.path }
    }

    /// The songs, with their stems on the master's clock. A song without a master gets a mix of its stems.
    /// - fallback: where that mix goes when the stems' own folder cannot be written to.
    func build(ffmpeg: String?, fallback: String, cancelled: () -> Bool = { false }) throws -> [Song] {
        guard canImport else { throw PreparedState.Unsupported(problems.first ?? "Choose how these files belong together.") }
        return try songs.map { song in
            if cancelled() { throw CancellationError() }
            let parts = files(of: song).filter { $0.role != "none" }, stems = parts.filter { $0.role != "master" }
            var notes: [String] = [], offset = 0, isAligned = true
            let audio: String
            if let master = parts.first(where: { $0.role == "master" }) {
                audio = master.path
                if !stems.isEmpty {
                    if let (lag, likeness) = StemMix.lag(of: stems.map(\.path), behind: audio, ffmpeg: ffmpeg) {
                        // One that matches this well is the same performance, whatever its length.
                        if likeness >= 0.5 {
                            if abs(lag) >= 0.005 {
                                offset = Int((lag * 1e6).rounded())
                                notes.append("The stems start \(Int(abs(lag * 1000).rounded())) ms \(lag > 0 ? "later" : "earlier") than the master. Protoke lines them up.")
                            }
                        } else {
                            isAligned = false
                            notes.append("The stems do not sound like this master. Check that they belong together.")
                        }
                    } else { isAligned = false }
                }
            } else {
                audio = try StemMix.write(stems.map(\.path), named: Self.mixName(song), beside: Self.folder(stems[0].path), fallback: fallback, ffmpeg: ffmpeg)
                let made = (audio as NSString).lastPathComponent
                notes.append(stems.count == 1 ? "There is no master, so the song is only \(stems[0].name)." : "Mixed \(stems.count) stems into \(made).")
            }
            var used: [String: Int] = [:]
            let rows = stems.map { file -> Song.Stem in
                used[file.role, default: 0] += 1
                return .init(id: used[file.role] == 1 ? file.role : "\(file.role)-\(used[file.role]!)", role: file.role, path: file.path, offset: offset, isAligned: isAligned)
            }
            var folders: [String] = []
            for part in parts where !folders.contains(Self.folder(part.path)) { folders.append(Self.folder(part.path)) }
            for place in folders where Self.isStemFolder((place as NSString).lastPathComponent) && !folders.contains(Self.folder(place)) { folders.append(Self.folder(place)) }
            return Song(audio: audio, stems: rows, notes: notes, folders: folders)
        }
    }
}

/// Importing with the tools of this installation.
extension StudioContext {
    public func importPlan(_ paths: [String], mode: ImportPlan.Mode, source: ImportPlan.Source) throws -> ImportPlan { try ImportPlan(paths, mode: mode, source: source, ffprobe: ffprobe) }
    public func importPlan(_ plan: ImportPlan, adding paths: [String]) throws -> ImportPlan { var plan = plan; try plan.add(paths, ffprobe: ffprobe); return plan }
    public func importPlan(_ plan: ImportPlan, together: Bool) -> ImportPlan { var plan = plan; plan.answer(together: together, ffprobe: ffprobe); return plan }

    public func importedSongs(_ plan: ImportPlan) throws -> [ImportPlan.Song] { try plan.build(ffmpeg: ffmpeg, fallback: cache + "/mixes", cancelled: { Task.isCancelled }) }
}

/// Stems added together: as a master for a song that has none, and to find where they lie on the clock of one that has.
enum StemMix {
    /// Both channels, by the system's decoder or FFmpeg.
    static func stereo(_ path: String, rate: Int, ffmpeg: String?) throws -> (left: [Float], right: [Float]) {
        if let own = try? AudioDecoder.stereo(URL(fileURLWithPath: path), rate: rate) { return own }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protoke-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try AudioDecoder.stereo(URL(fileURLWithPath: SongAudio.readable(path, ffmpeg: ffmpeg, folder: folder.path)), rate: rate)
    }

    private static func add(_ more: [Float], to sum: inout [Float]) {
        if more.count > sum.count { sum += [Float](repeating: 0, count: more.count - sum.count) }
        sum.withUnsafeMutableBufferPointer { sum in more.withUnsafeBufferPointer { more in for i in more.indices { sum[i] += more[i] } } }
    }

    /// A 16-bit mix that never replaces a file. It is made quieter only as far as it would clip.
    static func write(_ paths: [String], named name: String, beside folder: String, fallback: String, ffmpeg: String?) throws -> String {
        let rate = min(192_000, paths.compactMap { try? AudioDecoder.info(URL(fileURLWithPath: $0)).rate }.max() ?? 48_000)
        var left: [Float] = [], right: [Float] = []
        for path in paths {
            let part = try stereo(path, rate: rate, ffmpeg: ffmpeg)
            add(part.left, to: &left)
            add(part.right, to: &right)
        }
        guard !left.isEmpty else { throw PreparedState.Unsupported("The stems are empty.") }
        let peak = max(left.reduce(0) { max($0, abs($1)) }, right.reduce(0) { max($0, abs($1)) }), gain = peak > 0.99 ? 0.99 / peak : 1
        let data = wave(left, right, rate: rate, gain: gain)
        for place in [folder, fallback] {
            if place == fallback { try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true) }
            for number in 1..<100 {
                let path = TrackDiscovery.join(place, (number == 1 ? name : "\(name) \(number)") + ".wav")
                if let known = FileManager.default.contents(atPath: path) { if known == data { return path }; continue }
                do { try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting); return path } catch { break }
            }
        }
        throw PreparedState.Unsupported("The mix cannot be written beside the stems.")
    }
    /// A copy that starts `offset` seconds into silence, or loses that much of its start, and is as long as the song.
    static func place(_ path: String, at offset: Double, seconds: Double, into copy: String, ffmpeg: String?) throws {
        let rate = min(48_000, (try? AudioDecoder.info(URL(fileURLWithPath: path)).rate) ?? 48_000)
        let part = try stereo(path, rate: rate, ffmpeg: ffmpeg), shift = Int((offset * Double(rate)).rounded()), count = Int((seconds * Double(rate)).rounded())
        func placed(_ samples: [Float]) -> [Float] { (0..<count).map { samples.indices.contains($0 - shift) ? samples[$0 - shift] : 0 } }
        try wave(placed(part.left), placed(part.right), rate: rate, gain: 1).write(to: URL(fileURLWithPath: copy), options: .atomic)
    }

    private static func wave(_ left: [Float], _ right: [Float], rate: Int, gain: Float) -> Data {
        var data = Data(capacity: 44 + left.count * 4)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); put(UInt32(36 + left.count * 4)); data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(2)); put(UInt32(rate)); put(UInt32(rate * 4)); put(UInt16(4)); put(UInt16(16))
        data.append(contentsOf: "data".utf8); put(UInt32(left.count * 4))
        var frames = [Int16](repeating: 0, count: left.count * 2)
        for i in left.indices { (frames[2 * i], frames[2 * i + 1]) = (whole(left[i] * gain).littleEndian, whole(right[i] * gain).littleEndian) }
        frames.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
    private static func whole(_ value: Float) -> Int16 { Int16(max(-32_768, min(32_767, (value * 32_767).rounded()))) }

    /// How much later than the master the stems start, in seconds, and how alike the two sound there, up to 1.
    static func lag(of stems: [String], behind master: String, ffmpeg: String?) -> (lag: Double, likeness: Double)? {
        let rate = 8000
        guard let whole = try? stereo(master, rate: rate, ffmpeg: ffmpeg) else { return nil }
        let song = zip(whole.left, whole.right).map { $0 + $1 }
        var sum: [Float] = []
        for path in stems {
            guard let part = try? stereo(path, rate: rate, ffmpeg: ffmpeg) else { return nil }
            add(zip(part.left, part.right).map { $0 + $1 }, to: &sum)
        }
        /// Rises in level, 5 ms apart: what two mixes of one performance share.
        func rises(_ samples: [Float]) -> [Float] {
            let hop = rate / 200
            let level = stride(from: 0, to: max(0, samples.count - hop), by: hop).map { i in log(samples[i..<i + hop].reduce(Float(1e-6)) { $0 + $1 * $1 }) }
            return zip(level.dropFirst(), level).map { max(0, $0 - $1) }
        }
        func likeness(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Double {
            var ab = 0.0, aa = 1e-12, bb = 1e-12
            for (x, y) in zip(a, b) { ab += Double(x * y); aa += Double(x * x); bb += Double(y * y) }
            return ab / (aa * bb).squareRoot()
        }
        let a = rises(song), b = rises(sum), reach = 2000
        guard a.count > 400, b.count > 400 else { return nil }
        // Up to 10 s either way, first on the rises, then on the samples themselves around the loudest half minute.
        var best = (lag: 0, value: -1.0)
        for lag in -reach...reach {
            let from = max(0, lag), to = min(a.count, b.count + lag)
            guard to - from > 400 else { continue }
            // Half of the overlap is enough to tell, and a tie goes to the smaller shift.
            let value = likeness(a[from..<to], b[(from - lag)..<(to - lag)]) - 1e-6 * Double(abs(lag))
            if value > best.value { best = (lag, value) }
        }
        let length = min(rate * 30, min(song.count, sum.count) / 2), middle = best.lag * rate / 200, slack = rate / 100
        var start = 0, loudest: Float = -1
        for from in stride(from: max(0, middle + slack), to: min(song.count, sum.count + middle) - length - slack, by: rate) {
            let level = stride(from: from, to: from + length, by: 7).reduce(Float(0)) { $0 + abs(song[$1]) }
            if level > loudest { (start, loudest) = (from, level) }
        }
        guard loudest >= 0 else { return (Double(middle) / Double(rate), max(0, best.value)) }
        var fine = (lag: middle, value: -1.0)
        for lag in (middle - slack)...(middle + slack) where start - lag >= 0 && start - lag + length <= sum.count {
            let value = likeness(song[start..<start + length], sum[(start - lag)..<(start - lag + length)])
            if value > fine.value { fine = (lag, value) }
        }
        return (Double(fine.lag) / Double(rate), max(0, fine.value))
    }
}
