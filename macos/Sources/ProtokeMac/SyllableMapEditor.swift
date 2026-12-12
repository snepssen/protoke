import ProtokePhonetics
import SwiftUI

struct SyllableMapEditor: View {
    let word: String
    let wordStart: Double
    let wordEnd: Double
    let listen: (Double, Double) -> Void
    let save: ([KaraokeTiming.Syllable]?) -> Void
    @State private var written: String
    @State private var starts: [Double]
    @State private var ends: [Double]
    @State private var mapped: Bool

    init(word: String, syllables: [TimingEnhancement.Syllable], rate: Int, wordStart: Double, wordEnd: Double,
         current: [KaraokeTiming.Syllable]?,
         listen: @escaping (Double, Double) -> Void, save: @escaping ([KaraokeTiming.Syllable]?) -> Void) {
        self.word = word
        self.wordStart = wordStart
        self.wordEnd = wordEnd
        self.listen = listen
        self.save = save
        _starts = State(initialValue: current?.map(\.start) ?? syllables.map { Double($0.span.start) / Double(rate) })
        _ends = State(initialValue: current?.map(\.end) ?? syllables.map { Double($0.span.end) / Double(rate) })
        _written = State(initialValue: current?.map(\.text).joined(separator: "|") ?? word)
        _mapped = State(initialValue: current != nil)
    }

    var body: some View {
        let pieces = written.components(separatedBy: "|")
        let supportedRange = starts.first.map { $0 >= wordStart - 1e-8 } == true
            && ends.last.map { $0 <= wordEnd + 1e-8 } == true
        let valid = supportedRange && pieces.count == starts.count && !pieces.contains(where: \.isEmpty)
            && pieces.joined().utf8.elementsEqual(word.utf8)
            && zip(starts, ends).allSatisfy { $0.isFinite && $1.isFinite && $0 >= 0 && $1 - $0 >= 0.01 - 1e-8 }
            && zip(ends, starts.dropFirst()).allSatisfy { $0 <= $1 + 1e-8 }
        VStack(alignment: .leading, spacing: 7) {
            TextField("Written syllables separated by |", text: $written)
            Text("Use \(starts.count) pieces and keep the original spelling, including punctuation.")
                .font(.caption).foregroundStyle(.secondary)
            let seconds = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(3))
            Text("Word range \(wordStart.formatted(seconds))–\(wordEnd.formatted(seconds)) s")
                .font(.caption).foregroundStyle(.secondary)
            if !supportedRange {
                Text("Keep the syllables inside this range or approve a different word boundary in Timing changes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(starts.indices, id: \.self) { i in
                HStack {
                    Text(pieces.indices.contains(i) ? pieces[i] : "")
                        .frame(minWidth: 70, alignment: .leading)
                    TextField("Onset seconds", value: $starts[i], format: .number.precision(.fractionLength(3)))
                        .accessibilityLabel("Syllable \(i + 1) onset seconds").frame(width: 125)
                    TextField("Offset seconds", value: $ends[i], format: .number.precision(.fractionLength(3)))
                        .accessibilityLabel("Syllable \(i + 1) offset seconds").frame(width: 125)
                    Button("Audition syllable", systemImage: "play.fill") { listen(starts[i], ends[i]) }.buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Approve Syllables") {
                    save(starts.indices.map { i in .init(text: pieces[i], start: starts[i], end: ends[i]) })
                    mapped = true
                }.disabled(!valid)
                if mapped {
                    Button("Use Word Timing") { save(nil); mapped = false }
                }
            }
        }.onChange(of: written) { mapped = false }
    }
}
