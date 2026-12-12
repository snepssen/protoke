import Foundation

/// Ranges are in UTF-16 code units in the untouched source, as used by NSRange.
public struct LyricRange: Codable, Hashable, Sendable {
    public let start: Int
    public let length: Int

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }

    public var id: String { "\(start):\(length)" }
}

public struct LyricSource: Codable, Equatable, Sendable {
    public let text: String
    public let lines: [Line]

    public struct Line: Codable, Equatable, Identifiable, Sendable {
        public let range: LyricRange
        public let words: [Word]
        public var id: String { range.id }
    }

    public struct Word: Codable, Equatable, Identifiable, Sendable {
        public let range: LyricRange
        public let text: String
        public var id: String { range.id }
    }

    public init(_ text: String) {
        self.text = text
        var position = 0
        let pattern = /[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}\p{N}]+)*/
        lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            defer { position += line.utf16.count + (line.endIndex < text.endIndex ? text[line.endIndex].utf16.count : 0) }
            let words = line.matches(of: pattern).map { match in
                Word(range: LyricRange(start: position + line[..<match.range.lowerBound].utf16.count,
                                       length: match.output.utf16.count),
                     text: String(match.output))
            }
            return Line(range: LyricRange(start: position, length: line.utf16.count), words: words)
        }
    }

    public var words: [Word] { lines.flatMap(\.words) }
}

public enum VocalEvent: String, Codable, Equatable, Sendable {
    case breath, humming, laughter, scream, whisper, sibilance, frication
    case sustainedVowel, glide, mouthPercussion, soundEffect, unknown
}

public struct ExpectedPhone: Codable, Equatable, Sendable {
    public let symbol: String
    public let display: [LyricRange]
    public init(_ symbol: String, display: [LyricRange] = []) {
        self.symbol = symbol
        self.display = display
    }
}

public struct ExpectedSyllable: Codable, Equatable, Sendable {
    public let phones: [ExpectedPhone]
    public let nucleus: Int?
    public let stress: Stress?

    public enum Stress: String, Codable, Equatable, Sendable { case primary, secondary }

    public init(phones: [ExpectedPhone], nucleus: Int? = nil, stress: Stress? = nil) {
        self.phones = phones
        self.nucleus = nucleus
        self.stress = stress
    }
}

public struct Pronunciation: Codable, Equatable, Sendable {
    public let syllables: [ExpectedSyllable]
    public let event: VocalEvent?

    public init(syllables: [ExpectedSyllable], event: VocalEvent? = nil) {
        self.syllables = syllables
        self.event = event
    }
}

public struct PronunciationOverride: Codable, Equatable, Sendable {
    public let language: String?
    public let variants: [Pronunciation]?

    public init(language: String? = nil, variants: [Pronunciation]? = nil) {
        self.language = language
        self.variants = variants
    }
}

public protocol Phonemizer: Sendable {
    func pronounce(_ word: LyricSource.Word, language: String) throws -> [Pronunciation]
}

public struct PronouncedWord: Codable, Equatable, Identifiable, Sendable {
    public let wordID: String
    public let language: String
    public let variants: [Pronunciation]
    public var id: String { wordID }
}

public enum PhoneticError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}

public func preparePronunciations(
    for lyrics: LyricSource, language: String, overrides: [String: PronunciationOverride] = [:],
    using phonemizer: (any Phonemizer)? = nil
) throws -> [PronouncedWord] {
    guard !language.isEmpty else { throw PhoneticError.invalid("Supply a default language for the lyrics.") }
    let words = lyrics.words
    guard !words.isEmpty else { throw PhoneticError.invalid("The lyric text contains no words.") }
    guard Set(overrides.keys).isSubset(of: Set(words.map(\.id))) else {
        throw PhoneticError.invalid("A pronunciation override refers to a word outside this lyric revision.")
    }
    var graphemeBoundaries: Set<Int> = [0]
    var position = 0
    for character in lyrics.text {
        position += character.utf16.count
        graphemeBoundaries.insert(position)
    }
    return try words.map { word in
        try Task.checkCancellation()
        let override = overrides[word.id]
        let code = override?.language ?? language
        let variants = try override?.variants ?? phonemizer?.pronounce(word, language: code) ?? []
        for variant in variants {
            guard variant.event != nil || !variant.syllables.isEmpty else {
                throw PhoneticError.invalid("Empty pronunciation for \(word.text).")
            }
            for syllable in variant.syllables {
                guard !syllable.phones.isEmpty,
                      syllable.nucleus.map(syllable.phones.indices.contains) ?? true else {
                    throw PhoneticError.invalid("Invalid syllable for \(word.text).")
                }
                for phone in syllable.phones {
                    guard !phone.symbol.isEmpty, phone.display.allSatisfy({ range in
                        let (end, overflow) = range.start.addingReportingOverflow(range.length)
                        return !overflow && range.length > 0 && range.start >= word.range.start
                            && end <= word.range.start + word.range.length
                            && graphemeBoundaries.contains(range.start) && graphemeBoundaries.contains(end)
                    }) else {
                        throw PhoneticError.invalid("Invalid phone or display mapping for \(word.text).")
                    }
                }
            }
        }
        return PronouncedWord(wordID: word.id, language: code, variants: variants)
    }
}
