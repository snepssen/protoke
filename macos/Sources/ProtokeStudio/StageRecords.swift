import Foundation
import ProtokeDirector

/// What each analysis did for one song (`stage_health.Stages`). The last
/// report of a stage counts. Details never hold paths, lyrics or raw errors.
struct StageRecords {
    static let titles = [("vocals", "Vocal source"), ("recognition", "Speech recognition"), ("music", "Music-aware timing and vocal events"),
                         ("phonemes", "Sounds inside words"), ("pilot", "Experimental acoustic pilot"), ("sounds", "Experimental sound timing")]
    private var records: [String: PyDict] = [:]

    mutating func report(_ stage: String, _ status: String, _ detail: String = "", _ facts: [(String, PyValue)] = []) {
        let title = Self.titles.first { $0.0 == stage }!.1
        records[stage] = PyDict([("stage", .str(stage)), ("title", .str(title)), ("status", .str(status)), ("detail", .str(detail))] + facts.filter { !$0.1.isNone })
    }

    mutating func explain(_ stage: String, _ change: (String) -> String) {
        guard let row = records[stage] else { return }
        records[stage] = row.with(("detail", .str(change(row.text("detail")).stripped)))
    }

    func status(_ stage: String) -> String? { records[stage]?.text("status") }
    var rows: [PyValue] { Self.titles.compactMap { records[$0.0].map(PyValue.dict) } }
}
