import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Which words of a song are surely English, judged from the words around them.
///
/// Sound timing looks its sounds and letters up as English. In another language that would put cuts in the
/// wrong places, so words that are not surely English stay whole. The limits were set on short phrases from
/// macOS itself in 20 languages, not on songs (research/e51).
enum SpokenLanguage {
    static let around = 4, likely = 0.5, possible = 0.1

    static func english(_ words: [String]) -> [Bool] {
        #if canImport(NaturalLanguage)
        let plain = words.map { $0.lowercased() }
        var known: [Range<Int>: Double] = [:]
        func share(_ range: Range<Int>) -> Double {
            if let answer = known[range] { return answer }
            let reader = NLLanguageRecognizer()
            reader.processString(plain[range].joined(separator: " "))
            let answer = reader.languageHypotheses(withMaximum: 40)[.english] ?? 0
            known[range] = answer
            return answer
        }
        return plain.indices.map { i in
            // English spelling has no letters of its own beyond these; "café" and "żółć" both stay whole.
            guard !plain[i].unicodeScalars.contains(where: { $0.properties.isAlphabetic && !$0.isASCII }) else { return false }
            let first = max(0, i - around), last = min(plain.count, i + around + 1)
            guard share(first..<last) >= likely else { return false }
            // Where the language changes, one side of the word gives it away. At an end of the song there is no other side.
            return (i - first < around || share(first..<i + 1) >= possible) && (last - i - 1 < around || share(i..<last) >= possible)
        }
        #else
        return words.map { _ in false }
        #endif
    }
}
