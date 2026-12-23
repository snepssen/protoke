import Foundation
import ProtokeCore
import ProtokeNumerics
import ProtokeProject

/// `face_presets.py`: saved faces in `face-presets.json`, byte for byte as
/// Python writes them. Every value is read, limited and written the same way,
/// so a preset saved by either backend is the same preset.
actor FacePresets {
    struct Failure: LocalizedError { let errorDescription: String? }

    typealias Dials = OrderedJSON
    private let file: URL
    private let builtIn: [OrderedJSON]
    private let resting: OrderedJSON
    private let limits: OrderedJSON

    init(folder: URL, catalogue: OrderedJSON) {
        file = folder.appendingPathComponent("face-presets.json")
        builtIn = catalogue["expressions"]?.items ?? []
        let name = catalogue["defaultExpression"]
        resting = builtIn.first { $0["name"] == name }?["dials"] ?? .object([])
        limits = catalogue["options"]?["faceDials"] ?? .object([])
    }

    /// Missing dials come from the default face, and the rest are kept in range.
    nonisolated func clean(_ dials: OrderedJSON) -> Dials {
        func dial(_ value: OrderedJSON?, _ range: OrderedJSON, _ fallback: OrderedJSON?) -> OrderedJSON {
            guard let number = value.flatMap(Self.number), let limits = range.items?.compactMap(\.double), limits.count == 2 else { return fallback ?? .double(0) }
            return .double(pyMax(limits[0], pyMin(number, limits[1])))
        }
        func group(_ name: String) -> (String, OrderedJSON) {
            (name, .object((limits[name]?.fields ?? []).map { ($0.0, dial(dials[name]?[$0.0], $0.1, resting[name]?[$0.0])) }))
        }
        return .object([group("eye"), group("mouth"),
                        ("sharpness", dial(dials["sharpness"], limits["face"]?["sharpness"] ?? .null, resting["sharpness"])),
                        ("motion", dial(dials["motion"], limits["face"]?["motion"] ?? .null, .double(1)))])
    }

    /// Python's `float(value)`, or nil where it raises.
    private static func number(_ value: OrderedJSON) -> Double? {
        switch value {
        case .number: value.double
        case .bool(let flag): flag ? 1 : 0
        case .string(let text): Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: nil
        }
    }

    /// In file order. Not a dictionary: "é" typed and "é" from a file name
    /// are two names in the file but equal Swift strings.
    func load() -> [(name: String, dials: Dials)] {
        guard let data = try? Data(contentsOf: file), let stored = try? OrderedJSON.parse(data) else { return [] }
        return (stored.fields ?? []).filter { $0.1.fields != nil }.map { ($0.0, clean($0.1)) }
    }

    private static func same(_ one: String, _ other: String) -> Bool { one.utf8.elementsEqual(other.utf8) }

    func save(_ name: String, _ dials: OrderedJSON) throws {
        let name = PythonWords.prefix(PythonWords.strip(name), 48)
        guard !name.isEmpty else { throw Failure(errorDescription: "A preset needs a name") }
        guard !builtIn.contains(where: { $0["name"]?.text == name }) else {
            throw Failure(errorDescription: "'\(name)' is a built-in expression; choose another name")
        }
        var stored = try loadToChange()
        if let known = stored.firstIndex(where: { Self.same($0.name, name) }) { stored[known].dials = clean(dials) }
        else { stored.append((name, clean(dials))) }
        try write(stored)
    }

    func delete(_ name: String) throws {
        var stored = try loadToChange()
        stored.removeAll { Self.same($0.name, name) }
        try write(stored)
    }

    /// A file that is there but cannot be read holds someone's faces. Python
    /// would replace it with the new preset alone; this refuses.
    private func loadToChange() throws -> [(name: String, dials: Dials)] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file), let stored = try? OrderedJSON.parse(data), stored.fields != nil else {
            throw Failure(errorDescription: "The saved faces in face-presets.json cannot be read. Nothing was changed.")
        }
        return load()
    }

    private func write(_ stored: [(name: String, dials: Dials)]) throws {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeAtomically(Data(OrderedJSON.object(stored.map { ($0.name, $0.dials) }).dumped(indent: 1, sorted: true).utf8), to: file)
        } catch { throw Failure(errorDescription: "Could not save: \(error.localizedDescription)") }
    }

    func catalogue() -> OrderedJSON {
        .array(builtIn + load().sorted { OrderedJSON.precedes($0.name, $1.name) }.map { name, dials in
            .object([("name", .string(name)), ("label", .string(name)), ("face", .string("★")), ("builtin", .bool(false)), ("dials", dials)])
        })
    }
}

/// The two string operations names go through.
enum PythonWords {
    static func strip(_ text: String) -> String {
        func isSpace(_ s: Unicode.Scalar) -> Bool { s.properties.isWhitespace || (0x1C...0x1F).contains(s.value) }
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(String.UnicodeScalarView(scalars[first...last]))
    }

    /// `text[:count]`, by code point.
    static func prefix(_ text: String, _ count: Int) -> String { String(String.UnicodeScalarView(text.unicodeScalars.prefix(count))) }
}

extension OrderedJSON {
    /// A request's value. Whole numbers are spelled as integers, as the client sends them.
    init(_ value: JSONValue) {
        switch value {
        case .null: self = .null
        case .bool(let flag): self = .bool(flag)
        case .number(let number): self = number == number.rounded() && abs(number) < 1e15 ? .integer(Int(number)) : .double(number)
        case .string(let text): self = .string(text)
        case .array(let items): self = .array(items.map(OrderedJSON.init))
        case .object(let fields): self = .object(fields.map { ($0.key, OrderedJSON($0.value)) })
        }
    }
}
