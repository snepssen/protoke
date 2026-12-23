import Foundation
import ProtokeOnnx
import Testing
@testable import ProtokeRecognition

/// The parts of recognition that need no model. Whole songs are compared with
/// the Python engine by scripts/recognition_oracle.py.
@Suite struct RecognitionTests {
    /// Values onnx-asr 0.13's NumPy frontend gives for the same signal.
    @Test func featuresMatchTheReferenceFrontend() {
        let samples = (0..<24_000).map { i -> Float in
            let i = Double(i)
            let slide: Double = 0.3 * sin(i * i * 2.5e-6)
            let tone: Double = 0.1 * sin(i * 0.31) * i.truncatingRemainder(dividingBy: 4000) / 4000
            return Float(slide + tone)
        }
        let (values, columns, frames) = NemoFeatures(bins: 128).features(samples[...])
        #expect(columns == 151 && frames == 150)
        let reference: [Int: [Float]] = [
            0: [-0.32638571, 0.62798482, 0.39300156, -0.66488642, -0.48530367, 0],
            17: [-0.92893678, -0.93106145, 2.29399800, 0.51052499, 2.73827934, 0],
            64: [-0.31340620, -0.31435898, 4.62136459, 1.69098556, 1.79488182, 0],
            127: [-0.29598063, -0.29598063, 4.98218441, 1.61025238, 0.66767168, 0],
        ]
        for (bin, expected) in reference {
            for (column, value) in zip([0, 1, 50, 99, 149, 150], expected) {
                #expect(abs(values[bin * columns + column] - value) < 2e-4, "bin \(bin), frame \(column)")
            }
        }
    }

    @Test func filterbankMatchesTheReference() {
        let filters = NemoFeatures.slaneyFilters(bins: 128)
        for (bin, first, count, peak) in [(0, 1, 1, Float(0.02837754)), (17, 13, 2, 0.01599092), (64, 54, 3, 0.01881830), (127, 244, 12, 0.00522319)] {
            #expect(filters[bin].first == first && filters[bin].weights.count == count)
            // The reference was built in single precision: at most 2.2e-7 apart anywhere.
            #expect(abs(filters[bin].weights.max()! - peak) < 3e-7)
        }
    }

    @Test func longSongsAreCutWhereTheyAreQuiet() {
        let rate = 100
        var samples = [Float](repeating: 0.5, count: 400 * rate)
        for i in 100 * rate..<100 * rate + 50 { samples[i] = 0.001 }
        #expect(SongParts.cuts(samples, rate: rate, target: 110, maximum: 150).first == 100 * rate)
        let parts = SongParts.ranges(samples, rate: rate)
        #expect(parts.first?.lowerBound == 0 && parts.last?.upperBound == samples.count)
        #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(SongParts.ranges(Array(samples[..<(150 * rate)]), rate: rate).count == 1)
        #expect(SongParts.ranges([], rate: rate).isEmpty)
    }

    @Test func subwordTokensBecomeWords() {
        let words = Words.merge(tokens: [" may", "be", " ", " one", ".", " more"], times: [0.08, 0.16, 0.24, 0.32, 0.48, 0.48], end: 0.5)
        #expect(words.map(\.text) == ["maybe", "one.", "more"])
        #expect(words.map(\.start) == [0.08, 0.32, 0.48])
        #expect(words.map(\.end) == [0.24, 0.48, 0.52])      // never shorter than 40 ms
    }

    @Test func vocabularyKeepsItsOrderAndNeedsABlank() throws {
        let (tokens, blank) = try Parakeet.vocabulary("<unk> 0\n\u{2581}the 1\n<blk> 2\n")
        #expect(tokens == ["<unk>", " the", "<blk>"] && blank == 2)
        #expect(throws: OnnxError.self) { try Parakeet.vocabulary("a 0\n") }
        #expect(throws: OnnxError.self) { try Parakeet.vocabulary("a 0\n<blk> 2\n") }
    }

    @Test func missingFilesAndLibrariesAreExplained() {
        let nowhere = URL(fileURLWithPath: "/nonexistent")
        #expect(throws: OnnxError.self) { try Parakeet(model: nowhere, library: nowhere) }
        #expect(throws: OnnxError.self) { try OnnxRuntime(library: nowhere) }
        #expect(OnnxRuntime.library(besides: nowhere, environment: [:]) == nil)
        #expect(OnnxRuntime.library(besides: nil, environment: ["PROTOKE_ONNX_LIBRARY": "/a/b.dylib"])?.path == "/a/b.dylib")
    }
}
