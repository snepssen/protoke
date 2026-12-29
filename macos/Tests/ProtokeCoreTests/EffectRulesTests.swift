import Foundation
import ProtokeCore
import Testing

@Suite struct EffectRulesTests {
    private let character: StudioSettings = ["director": .bool(true), "directorGeneration": .string("e58"), "compositionMode": .string("protogen"), "directorArtwork": .string("depth")]

    @Test func eachCompositionOffersWhatItDraws() {
        #expect(WorkspaceRules.directorEffects(character, hasArtwork: true).map(\.id) == ["ribbons", "bars", "backdrop", "glow"])
        var picture = character
        picture["compositionMode"] = .string("artwork")
        #expect(WorkspaceRules.directorEffects(picture, hasArtwork: true).map(\.id) == ["lamps", "subjects", "sky", "snow", "haze", "glow"])
        picture["directorGeneration"] = .string("e54")
        #expect(WorkspaceRules.directorEffects(picture, hasArtwork: true).isEmpty)
    }

    @Test func oneOfRibbonsAndBarsAloneGetsTheWholeSong() {
        var look = character
        WorkspaceRules.turn("ribbons", on: false, in: &look)
        #expect(look["directorLook"] == .string("relay") && !WorkspaceRules.isOn("ribbons", look) && WorkspaceRules.isOn("bars", look))
        WorkspaceRules.turn("bars", on: false, in: &look)
        #expect(!WorkspaceRules.isOn("ribbons", look) && !WorkspaceRules.isOn("bars", look))
        WorkspaceRules.turn("ribbons", on: true, in: &look)
        #expect(look["directorLook"] == .string("silk"))
        WorkspaceRules.turn("bars", on: true, in: &look)
        #expect(look["directorLook"] == .string("auto") && WorkspaceRules.isOn("ribbons", look) && WorkspaceRules.isOn("bars", look))
    }

    @Test func aStrengthKeepsTheSwitch() {
        var look = character
        WorkspaceRules.turn("glow", on: false, in: &look)
        WorkspaceRules.setAmount(1.4, of: "glow", in: &look)
        #expect(!WorkspaceRules.isOn("glow", look) && WorkspaceRules.amount(of: "glow", look) == 1.4)
    }

    @Test func theStrobeCanBeTurnedOnAtAnyTimeAndBringsWhatItNeeds() {
        var look = character
        #expect(!WorkspaceRules.showsMotion(look))
        WorkspaceRules.strobe(true, in: &look, motion: ["frame": .bool(false)])
        #expect(WorkspaceRules.isStrobing(look) && look["motionControls"] != nil)
        #expect(WorkspaceRules.cost(of: "extremeMode") == .redraw)
        WorkspaceRules.strobe(false, in: &look, motion: [:])
        #expect(!WorkspaceRules.isStrobing(look))
    }

    @Test func songsWithARetiredPresetAreRecognised() {
        #expect(!WorkspaceRules.hasOlderAutomation([:]) && !WorkspaceRules.hasOlderAutomation(["automationPreset": .string("off"), "automationRoutes": .null]))
        #expect(WorkspaceRules.hasOlderAutomation(["automationPreset": .string("cinematic")]))
        #expect(WorkspaceRules.hasOlderAutomation(["automationPreset": .string("off"), "automationRoutes": .array([.object([:])])]))
    }

    @Test func aSavedLookNoLongerBringsAPresetNobodyCanChange() {
        let look = WorkspaceRules.withoutAutomation(["automationPreset": .string("winter"), "automationIntensity": .number(1.2), "accent": .string("#123456")])
        #expect(look == ["accent": .string("#123456")])
    }

    @Test func lyricsCanBeSkippedWhenThePictureFollowsTheMusic() {
        #expect(WorkspaceRules.canSkipLyrics(["director": .bool(true)]) && WorkspaceRules.canSkipLyrics(["visualMode": .string("party")]))
        #expect(!WorkspaceRules.canSkipLyrics(["director": .bool(false), "visualMode": .string("still")]))
    }
}
