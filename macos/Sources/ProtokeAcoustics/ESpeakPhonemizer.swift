import Foundation
import ProtokePhonetics

/// Uses eSpeak NG as a program of its own: the one inside the Mac app, or an installed one.
public struct ESpeakPhonemizer: Phonemizer {
    private let executable: URL

    /// The app's own eSpeak NG has its voices in the app's resources and has to be told where. An installed one knows.
    static func environment(for executable: URL, _ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let voices = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/espeak-ng-data")
        return FileManager.default.fileExists(atPath: voices.path) ? base.merging(["ESPEAK_DATA_PATH": voices.path]) { $1 } : base
    }

    public init(executable: URL) { self.executable = executable }

    public func pronounce(_ word: LyricSource.Word, language: String) throws -> [Pronunciation] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.environment = Self.environment(for: executable)
        process.arguments = ["-q", "--ipa=1", "-v", language, "--", word.text]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PhoneticError.invalid("eSpeak NG could not use voice \(language).")
        }
        try Task.checkCancellation()
        // Parenthesised eSpeak language switches such as (en) are metadata.
        let ipa = String(decoding: data, as: UTF8.self).replacing(/\([^)]*\)/, with: "")
        let symbols = ipa.split(whereSeparator: { $0 == "_" || $0.isWhitespace })
        let phones = symbols.compactMap { symbol -> (ExpectedPhone, ExpectedSyllable.Stress?)? in
            let stress: ExpectedSyllable.Stress? = symbol.first == "ˈ" ? .primary : symbol.first == "ˌ" ? .secondary : nil
            let label = symbol.filter { $0 != "ˈ" && $0 != "ˌ" }
            guard !label.isEmpty else { return nil }
            return (ExpectedPhone(label, display: [word.range]), stress)
        }
        guard !phones.isEmpty else { return [] }
        let vowels = "aeiouyɑɐɒæɛəɚɝɜɞɘɤɨɪɵɶɔœøɯʊʌɷʉʏ"
        let nuclei = phones.indices.filter { index in
            phones[index].0.symbol.first.map { vowels.contains($0) } ?? false
        }
        // Approximate default. Supplied pronunciation entries can specify exact syllables and mappings.
        let splits = zip(nuclei, nuclei.dropFirst()).map { previous, next in
            next - previous > 1 ? next - 1 : next
        }
        let bounds = [0] + splits + [phones.count]
        let syllables = zip(bounds, bounds.dropFirst()).map { start, end in
            let nucleus = nuclei.first { (start..<end).contains($0) }
            return ExpectedSyllable(phones: phones[start..<end].map { $0.0 },
                                    nucleus: nucleus.map { $0 - start }, stress: nucleus.flatMap { phones[$0].1 })
        }
        return [Pronunciation(syllables: syllables)]
    }
}
