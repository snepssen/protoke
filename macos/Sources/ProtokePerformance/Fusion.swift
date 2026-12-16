import Foundation

public struct TimedWord: Codable, Sendable, Equatable {
    public enum Timing: String, Codable, Sendable {
        /// Speech recogniser only (calibrated).
        case asr
        /// Speech recogniser's word, start taken from the music model where both heard the same word.
        case musicOnset = "music-onset"
        /// Music model only, in a gap the speech recogniser left empty.
        case musicGap = "music-gap"
        /// Music model, replacing a speech-recogniser passage after arbitration.
        case musicArbitration = "music-arbitration"
        /// Raw music-model word (before fusion).
        case music
    }
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double?
    public var timing: Timing
    public var source: String
    /// "uncertain" where neither recogniser's passage matches the written lyrics.
    public var language: String?

    public init(text: String, start: Double, end: Double, confidence: Double? = nil, timing: Timing, source: String, language: String? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
        self.timing = timing
        self.source = source
        self.language = language
    }

    func overlap(_ other: TimedWord) -> Double { min(end, other.end) - max(start, other.start) }
}

/// Frozen research configuration (E5 int8 M3 + E8a arbitration). Values are documented in
/// `docs/acoustic-performance.md`; changing one is a new configuration that must be re-benchmarked.
public struct FusionConfiguration: Codable, Sendable {
    public var asrShift = -0.077
    public var musicOnsetShift = -0.0657
    public var musicOffsetShift = 0.0612
    public var gapConfidence = 0.7
    public var arbitrationTheta = 0.8
    public var arbitrationDelta = 0.3
    public var arbitrationGamma = 1.5
    public var arbitrationConfidence = 0.85
    public var uncertainLanguage = 0.45
    public var repetitionGap = 0.6
    public init() {}
}

public struct ArbitrationPassage: Codable, Sendable {
    public enum Decision: String, Codable, Sendable { case keep, replace, uncertainLanguage = "uncertain-language" }
    public let start: Double
    public let end: Double
    public let asrText: String
    public let musicText: String
    public let lyricSimilarityASR: Double?
    public let lyricSimilarityMusic: Double?
    public let supportASR: Double
    public let supportMusic: Double
    public let musicCoverage: Double
    public let musicConfidence: Double
    public let decision: Decision
}

public struct RepetitionGroup: Codable, Sendable {
    public let kind: String
    public let text: String
    public let count: Int
    public let start: Double
    public let end: Double
    public let words: [Int]
}

public struct FusionResult: Codable, Sendable {
    public let words: [TimedWord]
    public let passages: [ArbitrationPassage]
    public let repetitions: [RepetitionGroup]
    public let counts: [String: Int]
}

public enum PerformanceFusion {
    /// Calibrated ASR words + music-model greedy words → M3 (onset retime, gap fill) → passage arbitration
    /// → recognised repetition groups. Confirmed words are never replaced; ASR word ends are kept.
    public static func fuse(asr raw: [TimedWord], posteriors: CharacterPosteriors, lyrics: [String]?,
                            configuration c: FusionConfiguration = .init()) -> FusionResult {
        let asr = raw.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { TimedWord(text: $0.text.trimmingCharacters(in: .whitespaces), start: $0.start + c.asrShift,
                             end: $0.end + c.asrShift, confidence: $0.confidence, timing: .asr, source: $0.source) }
        let music = posteriors.greedyWords().map {
            TimedWord(text: $0.text, start: $0.start + c.musicOnsetShift, end: $0.end + c.musicOffsetShift,
                      confidence: $0.confidence, timing: .music, source: $0.source)
        }
        var used = Set<Int>()
        var words = asr.map { w -> TimedWord in
            var best: Int?
            for (i, g) in music.enumerated() where !used.contains(i) && TextNorm.key(g.text) == TextNorm.key(w.text) && g.overlap(w) > 0 {
                if best == nil || g.overlap(w) > music[best!].overlap(w) { best = i }
            }
            guard let best else { return w }
            used.insert(best)
            var retimed = w
            retimed.start = music[best].start
            retimed.end = max(w.end, music[best].start + 0.04)
            retimed.timing = .musicOnset
            return retimed
        }
        let gaps = music.filter { g in (g.confidence ?? 0) >= c.gapConfidence && !asr.contains { g.overlap($0) > 0 } }
            .map { var g = $0; g.timing = .musicGap; g.source = "master"; return g }
        words = (words + gaps).sorted { $0.start < $1.start }
        let retimed = words.filter { $0.timing == .musicOnset }.count
        let (arbitrated, passages) = arbitrate(words, music: music, posteriors: posteriors, lyrics: lyrics, c)
        let groups = repetitions(arbitrated, gap: c.repetitionGap)
        return FusionResult(words: arbitrated, passages: passages, repetitions: groups,
                            counts: ["asr": asr.count, "musicWords": music.count, "retimed": retimed, "gapInserts": gaps.count,
                                     "replacedASR": passages.filter { $0.decision == .replace }.reduce(0) { n, p in
                                         n + arbitratedCount(p, asr: words) },
                                     "final": arbitrated.count])
    }

    private static func arbitratedCount(_ p: ArbitrationPassage, asr: [TimedWord]) -> Int {
        asr.filter { ($0.timing == .asr) && $0.start >= p.start - 1e-9 && $0.end <= p.end + 1e-9 }.count
    }

    /// Runs of ≥ 3 unconfirmed ASR words (gaps < 1 s, ≥ 1 s long).
    static func passages(_ words: [TimedWord]) -> [[Int]] {
        var runs = [[Int]](), current = [Int]()
        for (i, w) in words.enumerated() {
            if w.timing == .asr, current.isEmpty || w.start - words[current.last!].end < 1.0 {
                current.append(i)
            } else {
                if !current.isEmpty { runs.append(current) }
                current = w.timing == .asr ? [i] : []
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs.filter { $0.count >= 3 && words[$0.last!].end - words[$0.first!].start >= 1.0 }
    }

    static func lyricSimilarity(_ text: String, _ lyrics: [String]) -> Double {
        let s = TextNorm.letters(text)
        guard !s.isEmpty, !lyrics.isEmpty else { return 0 }
        let lw = lyrics.map(TextNorm.letters)
        let n = max(1, text.split(separator: " ").count)
        var best = 0.0
        for size in Set([max(1, Int(Double(n) * 0.7)), n, Int(Double(n) * 1.4) + 1]) {
            for i in 0..<max(1, lw.count - size + 1) {
                let candidate = lw[i..<min(lw.count, i + size)].joined()
                if abs(candidate.count - s.count) > max(s.count, 8) { continue }
                best = max(best, SequenceMatcher.ratio(s, candidate))
            }
        }
        return best
    }

    static func arbitrate(_ words: [TimedWord], music: [TimedWord], posteriors p: CharacterPosteriors,
                          lyrics: [String]?, _ c: FusionConfiguration) -> ([TimedWord], [ArbitrationPassage]) {
        var drop = Set<Int>(), added = [TimedWord](), marks = [(Double, Double)](), report = [ArbitrationPassage]()
        for run in passages(words) {
            let a = words[run.first!].start, b = words[run.last!].end
            let asrText = run.map { words[$0].text }.joined(separator: " ")
            let overlapping = music.filter { $0.end > a - 0.1 && $0.start < b + 0.1 }
            let musicText = overlapping.map(\.text).joined(separator: " ")
            let covered = overlapping.reduce(0.0) { sum, g in sum + max(0, min(b, g.end) - max(a, g.start)) }
            let coverage = min(1, covered / max(b - a, 1e-3))
            let confidence = overlapping.isEmpty ? 0 : overlapping.compactMap(\.confidence).reduce(0, +) / Double(overlapping.count)
            let window = p.window(a, b)
            func support(_ text: String) -> Double {
                p.support(window, sequence: text.split(separator: " ").flatMap { p.sequence(String($0)) }) ?? -9
            }
            let lp = lyrics.map { lyricSimilarity(asrText, $0) }
            let lm = lyrics.map { overlapping.isEmpty ? 0 : lyricSimilarity(musicText, $0) }
            let sp = support(asrText), sm = overlapping.isEmpty ? -9 : support(musicText)
            let ml = TextNorm.letters(musicText).count, pl = TextNorm.letters(asrText).count
            var decision = ArbitrationPassage.Decision.keep
            let comparable = ml >= 12 && (0.5...2.0).contains(Double(ml) / Double(max(pl, 1)))
            if comparable, let lp, let lm {
                if lm >= c.arbitrationTheta && lm - lp >= c.arbitrationDelta && coverage >= 0.5 { decision = .replace }
                else if lp < c.uncertainLanguage && lm < c.uncertainLanguage { decision = .uncertainLanguage }
            } else if comparable, sm - sp >= c.arbitrationGamma, confidence >= c.arbitrationConfidence, coverage >= 0.6 {
                decision = .replace
            }
            if decision == .replace {
                drop.formUnion(run)
                added += overlapping.map { var g = $0; g.timing = .musicArbitration; g.source = "master"; return g }
            } else if decision == .uncertainLanguage {
                marks.append((a, b))
            }
            report.append(ArbitrationPassage(start: a, end: b, asrText: asrText, musicText: musicText, lyricSimilarityASR: lp,
                                             lyricSimilarityMusic: lm, supportASR: sp, supportMusic: sm, musicCoverage: coverage,
                                             musicConfidence: confidence, decision: decision))
        }
        var kept = [TimedWord]()
        for (i, w) in words.enumerated() where !drop.contains(i) {
            if w.timing == .musicGap, added.contains(where: { $0.overlap(w) > 0 }) { continue }
            var copy = w
            if marks.contains(where: { $0.0 <= w.start && w.start < $0.1 }) { copy.language = "uncertain" }
            kept.append(copy)
        }
        return ((kept + added).sorted { $0.start < $1.start }, report)
    }

    /// Consecutive identical words with gaps under `gap` seconds; timings untouched.
    public static func repetitions(_ words: [TimedWord], gap: Double) -> [RepetitionGroup] {
        var out = [RepetitionGroup](), i = 0
        while i < words.count {
            let key = TextNorm.key(words[i].text)
            var j = i
            while !key.isEmpty, j + 1 < words.count, TextNorm.key(words[j + 1].text) == key, words[j + 1].start - words[j].end < gap {
                j += 1
            }
            if j > i {
                out.append(RepetitionGroup(kind: "recognised-repetition", text: key, count: j - i + 1,
                                           start: words[i].start, end: words[j].end, words: Array(i...j)))
            }
            i = j + 1
        }
        return out
    }
}
