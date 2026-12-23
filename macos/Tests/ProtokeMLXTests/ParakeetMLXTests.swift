import Foundation
import MLX
@testable import ProtokeMLX
import ProtokeRecognition
import XCTest

final class ParakeetMLXTests: XCTestCase {
    func testFilterbankMatchesLibrosaShape() {
        let filters = MelFeatures.slaneyFilters(bins: 128)
        XCTAssertEqual(filters.count, 128 * 257)
        XCTAssertTrue(filters.allSatisfy { $0 >= 0 })
        // Every bin hears something, and none hears the constant part.
        for bin in 0..<128 {
            XCTAssertGreaterThan(filters[bin * 257..<(bin + 1) * 257].max() ?? 0, 0)
            XCTAssertEqual(filters[bin * 257], 0)
        }
    }

    func testIncompleteModelIsRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertThrowsError(try ParakeetMLX(model: folder)) { XCTAssertTrue($0.localizedDescription.contains("config.json is missing")) }
    }

    /// The numbers of one real section against Python's, when they are here:
    /// PROTOKE_MLX_MODEL and PROTOKE_MLX_SECTION (samples, mel.f32, encoded.f32).
    func testSectionMatchesPython() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["PROTOKE_MLX_MODEL"], let folder = environment["PROTOKE_MLX_SECTION"].map(URL.init(fileURLWithPath:)),
              ParakeetMLX.problem() == nil else { throw XCTSkip("No MLX model, section or GPU library here.") }
        func floats(_ name: String) throws -> [Float] {
            try Data(contentsOf: folder.appendingPathComponent(name)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let engine = try ParakeetMLX(model: URL(fileURLWithPath: model))
        let samples = try floats("samples.f32"), features = try XCTUnwrap(engine.features(samples[...]))
        func difference(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { max($0, Swift.abs($1.0 - $1.1)) } }
        let mel = try floats("mel.f32"), encoded = try floats("encoded.f32")
        let heard = features.asArray(Float.self), answer = engine.encode(features).asArray(Float.self)
        XCTAssertEqual(heard.count, mel.count)
        XCTAssertEqual(answer.count, encoded.count)
        XCTAssertTrue((heard + answer).allSatisfy(\.isFinite))   // max() would skip a NaN
        print("mel differs by at most \(difference(heard, mel)), encoder by \(difference(answer, encoded))")
        XCTAssertLessThan(difference(heard, mel), 1e-3)
        XCTAssertLessThan(difference(answer, encoded), 1e-2)
    }
}
