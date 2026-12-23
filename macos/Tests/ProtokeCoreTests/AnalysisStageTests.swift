import Foundation
import Testing
@testable import ProtokeCore

/// Records as the packaged service sends them. Unknown facts and statuses must not make a song unreadable.
@Test func analysisStagesDecodeAndTellShortfallsFromChoices() throws {
    let rows = try JSONDecoder().decode([AnalysisStage].self, from: Data("""
    [{"stage":"recognition","title":"Speech recognition","status":"succeeded","detail":"","engine":"mlx-parakeet",
      "model":"8ae1","runtime":"parakeet-mlx 0.8.1, mlx 0.32.5"},
     {"stage":"music","title":"Music","status":"reused","detail":"","runtime":"1.24.2","words":32,"events":19,"eventsWithoutWords":1},
     {"stage":"pilot","title":"Pilot","status":"disabled","detail":"Switched off."},
     {"stage":"phonemes","title":"Sounds","status":"runtime-absent","detail":"This build cannot run it."},
     {"stage":"later","title":"Later","status":"something-new","detail":"","profile":{"rate":48000}}]
    """.utf8))
    #expect(rows.map(\.ran) == [true, true, false, false, false])
    #expect(rows.map(\.fellShort) == [false, false, false, true, true])
    #expect(rows[3].statusText == "Not in this build")
}

/// `packaged_health.py --track FILE` saves a real song from the packaged service.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PROTOKE_TRACK_JSON"] != nil))
func thePackagedServicesSongDecodes() throws {
    let path = try #require(ProcessInfo.processInfo.environment["PROTOKE_TRACK_JSON"])
    let track = try JSONDecoder().decode(Track.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    #expect(track.summary.stages?.count == 5)
    #expect(track.summary.stages?.contains(where: \.fellShort) == false)
}
