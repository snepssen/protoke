import Foundation
import Testing
@testable import ProtokeCore

struct WorkspaceRulesTests {
    @Test func appearanceEditsNeverReachPreparation() {
        let base: StudioSettings = ["font": .string("Inter"), "lineCount": .number(2), "compositionMode": .string("artwork"),
                                    "directorSeed": .number(7), "stemMode": .string("automatic")]
        func edited(_ key: String, _ value: JSONValue) -> WorkspaceRules.Cost {
            var next = base
            next[key] = value
            return WorkspaceRules.cost(from: base, to: next)
        }
        for (key, value) in [("font", JSONValue.string("Avenir Next")), ("accent", .string("#ff0000")), ("lyricPosition", .string("top")),
                             ("lineCount", .number(1)), ("faceStyle", .string("matrix")), ("faceVisor", .string("curved")),
                             ("faceExpression", .string("For posting")), ("faceGlow", .bool(false))] {
            #expect(edited(key, value) == .redraw, "\(key)")
        }
        for (key, value) in [("compositionMode", JSONValue.string("protogen")), ("directorIntensity", .number(0.8)),
                             ("directorCreativity", .number(0.2)), ("directorAesthetic", .string("neon")),
                             ("directorReducedMotion", .bool(true)), ("directorReducedFlashing", .bool(true))] {
            #expect(edited(key, value) == .redirect, "\(key)")
        }
        #expect(edited("stemMode", .string("supplied")) == .prepare)
        #expect(WorkspaceRules.cost(from: base, to: base) == .none)
    }

    @Test func categoriesDoNotOverlap() {
        let live = Set(WorkspaceRules.liveLookKeys + WorkspaceRules.visorKeys)
        let direction = Set(WorkspaceRules.directionKeys)
        let analysis = Set(WorkspaceRules.analysisKeys)
        let interface = Set(WorkspaceRules.interfacePreferenceKeys)
        #expect(live.isDisjoint(with: direction) && live.isDisjoint(with: analysis) && direction.isDisjoint(with: analysis))
        // Window state is never a render or project setting.
        #expect(interface.isDisjoint(with: live.union(direction).union(analysis)))
        #expect(interface.allSatisfy { WorkspaceRules.cost(of: $0) == .none })
    }

    @Test func facePresetIsAppliedExactlyAndAsymmetrically() {
        // A crooked smile: the anatomical left corner raised.
        let dials: StudioSettings = ["mouth": .object(["cornerLeft": .number(0.37), "cornerRight": .number(-0.12)]),
                                     "eye": .object(["tilt": .number(0.05)]), "motion": .number(0.6)]
        var settings: StudioSettings = ["faceDials": .object(["mouth": .object(["cornerLeft": .number(0), "cornerRight": .number(0)]),
                                                              "extra": .bool(true)]),
                                        "faceMotion": .number(1), "font": .string("Inter")]
        WorkspaceRules.applyFacePreset(name: "For posting", dials: dials, to: &settings)
        #expect(settings["faceDials"] == .object(dials))
        #expect(settings["faceExpression"] == .string("For posting"))
        #expect(settings["faceMotion"] == .number(0.6))
        #expect(settings["font"] == .string("Inter"))
    }

    /// The user's own saved presets, when present on this machine, survive a decode and reapply unchanged.
    @Test func savedPresetsRoundTripUnchanged() throws {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/protoke/face-presets.json")
        guard let data = try? Data(contentsOf: url) else { return }
        let saved = try JSONDecoder().decode([String: JSONValue].self, from: data)
        for (name, entry) in saved {
            guard let dials = entry.fields?["dials"]?.fields ?? entry.fields else { continue }
            var settings: StudioSettings = [:]
            WorkspaceRules.applyFacePreset(name: name, dials: dials, to: &settings)
            #expect(settings["faceDials"] == .object(dials), "\(name)")
        }
    }

    @MainActor @Test func overlappingPreviewRequestsCollapseToOneFollowUp() async {
        let coalescer = RequestCoalescer()
        var drawn: [Int] = []
        var latest = 0
        var release: CheckedContinuation<Void, Never>?
        var blocked = false
        // The follow-up re-runs this same request, as the app re-reads the latest
        // settings; only the first run waits, standing in for a slow recipe.
        let first = Task { @MainActor in
            await coalescer.run {
                let value = latest
                if !blocked {
                    blocked = true
                    await withCheckedContinuation { release = $0 }
                }
                drawn.append(value)
            }
        }
        while release == nil { await Task.yield() }
        #expect(coalescer.running)
        // Five edits arrive while the first recipe is in flight.
        for edit in 1...5 {
            latest = edit
            await coalescer.run { drawn.append(latest) }
        }
        release?.resume()
        await first.value
        #expect(drawn == [0, 5])
        #expect(!coalescer.running)
    }
}
