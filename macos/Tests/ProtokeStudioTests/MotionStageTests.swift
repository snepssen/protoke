import Foundation
import ProtokeDirector
import Testing
@testable import ProtokeStudio

private func row(_ pairs: (String, PyValue)...) -> PyValue { .dict(PyDict(pairs)) }

@Suite struct MotionStageTests {
    /// Forty seconds at 120 beats a minute, silent at first.
    private var analysis: MusicAnalysis {
        let beats = stride(from: 4.0, to: 40, by: 0.5).map { $0 }, strength = (0..<3200).map { (time: Double($0) / 80, level: $0 < 320 ? 0.0 : 0.9) }
        return MusicAnalysis(duration: 40, bands: [[Double]](repeating: [Double](repeating: 60, count: 22), count: 800), strength: strength, beats: beats, beatOffset: 0, vocals: nil, motion: nil, origin: 0)
    }
    private func settings(_ change: (String, PyValue)...) -> PyDict {
        var values = PyDict([("visualMode", "party"), ("partyEffect", "bounce"), ("accent", "#FF0000"), ("director", false),
                             ("motionControls", row(("frame", true), ("frameStrength", 0.8), ("frameSpeed", 1.0), ("lights", false), ("hue", false), ("enabled", ["bounce", "wave"])))])
        for (key, value) in change { values[key] = value }
        return values
    }
    private func made(_ settings: PyDict, isDirected: Bool = false, keeps: Bool = false) -> MotionStage? {
        MotionStage(analysis, settings, duration: 40, seed: 7, isDirected: isDirected, keeps: keeps)
    }

    @Test func thePictureBendsOnTheBeatAndRestsInSilence() throws {
        let motion = try #require(made(settings())), bounce = try #require(motion.score.tracks["bounce"])
        #expect(bounce[0..<230].allSatisfy { $0 == 0 })
        #expect(abs(bounce[615]) > 0.5 && abs(bounce[600]) < 0.01)
        #expect(motion.effect["scale"] == nil && motion.score.tracks["level"] == nil)
    }

    @Test func theSameSongAndChoicesGiveTheSameCurves() throws {
        let look = settings(("partyEffect", "shuffle"))
        #expect(try #require(made(look)).score.data() == #require(made(look)).score.data())
    }

    @Test func underTheDirectorItIsAChoiceOfItsOwn() throws {
        #expect(made(settings(), isDirected: true) == nil)
        #expect(!MotionStage.isNeeded(settings(), isDirected: true))
        let motion = try #require(made(settings(("directorMotion", true)), isDirected: true, keeps: true))
        #expect(motion.effect["values"]?["keep"]?.number == 1)
    }

    @Test func lightAndHueAloneStayWithTheArtwork() {
        let quiet = settings(("motionControls", row(("frame", false), ("lights", true), ("hue", true), ("enabled", []))))
        #expect(!MotionStage.isNeeded(quiet, isDirected: false))
    }

    @Test func theStrobeFlashesThreeFramesOnABeatThatSounds() throws {
        let flash = try #require(made(settings(("extremeMode", true)))?.score.tracks["flash"])
        #expect(flash[600..<603].allSatisfy { $0 > 0.19 } && flash[599] < 0 && flash[603] < 0)
        #expect(flash[0..<240].allSatisfy { $0 < 0 })
    }

    @Test func absurdityBendsWithoutAnyOtherChoiceAndOnlyChangesAFactor() throws {
        let off = settings(("visualMode", "still")), half = try #require(made(off.with(("directorAbsurdity", 0.5)))), whole = try #require(made(off.with(("directorAbsurdity", 1.0))))
        #expect(made(off) == nil)
        #expect(half.score.data() == whole.score.data())
        #expect(half.effect["scale"]?["size"]?.number == 2.5 && whole.effect["scale"]?["size"]?.number == 5)
    }

    // MARK: The director's effects

    private let chain: [PyValue] = ["ribbons", "towers", "cast", "bloom"].map { row(("effect", .str($0))) }

    @Test func nothingChangesUntilSomebodyChoosesSomething() {
        #expect(EffectChoices.apply(PyDict(), to: chain) == chain)
        #expect(EffectChoices.apply(PyDict([("directorEffects", row(("ribbons", row(("on", true), ("amount", 1.0)))))]), to: chain) == chain)
    }

    @Test func anEffectIsTurnedOffOrMadeStronger() {
        let shown = EffectChoices.apply(PyDict([("directorEffects", row(("ribbons", row(("on", false))), ("glow", row(("on", true), ("amount", 1.5)))))]), to: chain)
        #expect(shown.compactMap { $0["effect"]?.string } == ["towers", "cast", "bloom"])
        #expect(shown.last?["scale"]?["amount"]?.number == 1.5)
    }

    @Test func hazeCanGoWhileTheSkyStays() {
        let shown = EffectChoices.apply(PyDict([("directorEffects", row(("haze", row(("on", false)))))]), to: [row(("effect", "atmosphere"))])
        #expect(shown.first?["scale"]?["mist"]?.number == 0 && shown.first?["scale"]?["flash"] == nil)
    }

    @Test func onlyKnownChoicesAreKept() {
        let kept = EffectChoices.normalised(row(("bars", row(("amount", 9.0))), ("lasers", row(("on", true)))))
        #expect(kept["lasers"] == nil && kept["bars"]?["amount"]?.number == 2 && kept["bars"]?["on"]?.truth == true)
    }

    // MARK: Lettering

    @Test func aPatternIsNotTakenForOneEnormousLetter() {
        func polygon(_ top: Double, _ bottom: Double) -> PyValue { .list([[0.1, .float(top)], [0.9, .float(top)], [0.9, .float(bottom)], [0.1, .float(bottom)]]) }
        let artwork = row(("protection", row(("text", .list([polygon(0.26, 0.76), polygon(0.05, 0.2)])))))
        #expect(StageArtwork.letters(artwork, [0, 0, 1, 1]).map { $0[1] } == [0.05])
    }
}
