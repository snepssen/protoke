import Foundation
import XCTest
@testable import ProtokeDirector

/// Byte parity with `director.plan26` and `director.compile_plan`, recorded by
/// `scripts/director_oracle.py` and `scripts/composition_oracle.py` on the
/// research SSD. Set PROTOKE_DIRECTOR_ORACLE and PROTOKE_COMPOSITION_ORACLE to
/// their folders; each test is skipped when its folder is absent.
final class DirectorParityTests: XCTestCase {
    func testEveryRecordedPlanMatchesPython() throws {
        try compare("PROTOKE_DIRECTOR_ORACLE", DirectorRequest.run)
    }

    func testEveryRecordedCompositionMatchesPython() throws {
        try compare("PROTOKE_COMPOSITION_ORACLE", DirectorRequest.compile)
    }

    private func compare(_ variable: String, _ answer: @Sendable (PyValue) throws -> PyDict) throws {
        let path = ProcessInfo.processInfo.environment[variable] ?? ""
        try XCTSkipIf(path.isEmpty || !FileManager.default.fileExists(atPath: path), "No oracle in \(variable)")
        let folder = URL(fileURLWithPath: path)
        let cases = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".request.json") }.sorted()
        XCTAssertFalse(cases.isEmpty)
        // Cases are independent, and an unoptimised test build is slow, so they share the cores.
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: cases.count) { index in
            let stem = String(cases[index].dropLast(".request.json".count))
            guard let input = try? Data(contentsOf: folder.appendingPathComponent(cases[index])),
                  let request = try? PyValue.parse(input),
                  let expected = try? Data(contentsOf: folder.appendingPathComponent(stem + ".expected.json")) else {
                return results.add(stem)
            }
            let actual = (try? answer(request)).map { PyValue.dict($0).dumped() } ?? Data("{\"error\": true}".utf8)
            if actual != expected { results.add(stem) }
        }
        let mismatches = results.sorted
        XCTAssertEqual(mismatches, [], "\(mismatches.count) of \(cases.count) cases differ")
    }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var stems: [String] = []
    func add(_ stem: String) { lock.withLock { stems.append(stem) } }
    var sorted: [String] { lock.withLock { stems.sorted() } }
}
