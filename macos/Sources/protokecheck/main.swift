import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ProtokeCore

if CommandLine.arguments.count == 1 {
    var draft = TimingDraft(low: 1, high: 2, start: 1.3, end: 1.7)
    draft.moveStart(to: 0)
    draft.moveEnd(to: 3)
    precondition(draft.start == 1 && draft.end == 2 && draft.canSave)
    print("ProtokeCore OK")
} else {
    let ready = URL(fileURLWithPath: CommandLine.arguments[1])
    let api = try JSONDecoder().decode(StudioAPI.self, from: Data(contentsOf: ready))
    let arguments = Array(CommandLine.arguments.dropFirst(2))
    let defaults: StudioSettings = try await api.request("api/defaults")
    let stats: Statistics = try await api.request("api/stats")
    print("Connected to Protoke · FFmpeg \(defaults["ffmpeg"]?.flag == true ? "available" : "missing") · \(stats.total) exports")
    if let audio = arguments.first {
        let assets: Assets = try await api.request("api/assets", ["files": .strings([audio])])
        guard let song = assets.items.first else { fatalError("Audio was not found") }
        var options: StudioSettings = ["tracks": .array([song.input]), "waveform": .string("center"),
                                      "reuseJson": .bool(true), "separateVocals": .bool(false),
                                      "visualMode": .string("still")]
        if arguments.count > 1 { options["outputDir"] = .string(arguments[1]) }
        let batch: JobID = try await api.request("api/studio/prepare", options)
        func waitForJob() async throws -> Job {
            for _ in 0..<600 {
                let job: Job = try await api.request("api/status/\(batch.jobId)")
                if !job.running { return job }
                try await Task.sleep(for: .milliseconds(500))
            }
            throw StudioAPI.Failure.request("The studio job took too long")
        }
        let prepared = try await waitForJob()
        guard prepared.status == "review" else {
            throw StudioAPI.Failure.request(prepared.errors.joined(separator: "\n"))
        }
        let path = "api/studio/\(batch.jobId)/0/track"
        let track: Track = try await api.request(path)
        guard let focus = track.focus, let visuals = track.visuals, !visuals.wave.isEmpty else {
            throw StudioAPI.Failure.request("The fixture needs an editable word and a waveform")
        }
        let draft = TimingDraft(focus)
        guard draft.canSave else { throw StudioAPI.Failure.request("The fixture has no free timing space") }
        let key: StudioSettings = ["jobId": .string(batch.jobId), "track": .number(0)]
        var command = key
        command["word"] = .number(Double(focus.index))
        command["start"] = .number(draft.start)
        command["end"] = .number(draft.end)
        command["position"] = .number(draft.start)
        let _: StudioSettings = try await api.request("api/studio/clip", command)
        var head = URLRequest(url: api.media(batch.jobId, 0, "audio"))
        head.httpMethod = "HEAD"
        let (body, headers) = try await URLSession.shared.data(for: head)
        guard body.isEmpty, (headers as? HTTPURLResponse)?.value(forHTTPHeaderField: "Accept-Ranges") == "bytes" else {
            throw StudioAPI.Failure.request("The audio stream did not answer a media header probe")
        }
        var range = URLRequest(url: api.media(batch.jobId, 0, "preview"))
        range.setValue("bytes=0-63", forHTTPHeaderField: "Range")
        let (media, response) = try await URLSession.shared.data(for: range)
        guard (response as? HTTPURLResponse)?.statusCode == 206,
              media.count == 64, String(decoding: media[4..<8], as: UTF8.self) == "ftyp" else {
            throw StudioAPI.Failure.request("The proof video did not support media ranges")
        }
        var saved: Track = try await api.request("api/studio/word", command)
        guard saved.words[focus.index].manual == true else {
            throw StudioAPI.Failure.request("Manual timing was not applied")
        }
        while let missing = saved.focus {
            var skip = key
            skip["word"] = .number(Double(missing.index))
            skip["leaveUntimed"] = .bool(true)
            saved = try await api.request("api/studio/word", skip)
        }
        let _: JobID = try await api.request("api/studio/render", key)
        let finished = try await waitForJob()
        guard finished.status == "done", finished.results.count == 1,
              FileManager.default.fileExists(atPath: finished.results[0]) else {
            throw StudioAPI.Failure.request(finished.errors.joined(separator: "\n"))
        }
        print("Prepared \(track.words.count) words, previewed, saved timing and exported \(finished.results[0])")
    }
}
