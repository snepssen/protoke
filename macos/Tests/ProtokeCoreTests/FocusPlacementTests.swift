import Testing
@testable import ProtokeCore

@Suite struct FocusPlacementTests {
    private let settings: StudioSettings = ["lyricDisplay": .string("focus"), "focusX": .number(0.5), "focusY": .number(0.74), "focusSize": .number(0.12)]

    @Test func aPressTakesTheTextUnderIt() {
        #expect(FocusPlacement.handle(at: 0.5, 0.74, settings) == .active)
        #expect(FocusPlacement.handle(at: 0.5, 0.86, settings.merging(["focusNextPlace": .string("below")]) { $1 }) == .next)
        #expect(FocusPlacement.handle(at: 0.8, 0.74, settings) == .next && FocusPlacement.handle(at: 0.7, 0.74, settings) == .active)
        #expect(FocusPlacement.handle(at: 0.1, 0.1, settings) == .active)
        var alone = settings
        alone["focusAhead"] = .string("none")
        #expect(FocusPlacement.handle(at: 0.5, 0.86, alone) == .active)
    }

    @Test func draggingTheActiveTextKeepsTheDistanceAndFindsTheMiddle() {
        let moved = FocusPlacement.moved(.active, from: settings, by: 0.1, -0.235)
        #expect(moved == ["focusX": .number(0.6), "focusY": .number(0.5)])
        #expect(FocusPlacement.moved(.active, from: settings, by: 3, 3) == ["focusX": .number(0.95), "focusY": .number(0.95)])
    }

    @Test func upcomingTextMovesOnItsOwnAndStaysInThePicture() {
        #expect(FocusPlacement.moved(.next, from: settings, by: 0.005, -0.3) == ["focusNextX": .number(0), "focusNextY": .number(-0.3)])
        #expect(FocusPlacement.moved(.next, from: settings, by: 0.1, 0.004) == ["focusNextX": .number(0.1), "focusNextY": .number(0)])
        let far = settings.merging(FocusPlacement.moved(.next, from: settings, by: 3, 3)) { $1 }
        #expect(abs(FocusPlacement.spot(.next, far).x - 0.97) < 1e-9 && abs(FocusPlacement.spot(.next, far).y - 0.97) < 1e-9)
    }

    @Test func theBoxesNeverOverlapAndUpcomingTextStartsAfterTheActiveOne() {
        for side in ["left", "center", "right"] {
            for format in ["landscape", "portrait"] {
                let look = settings.merging(["focusAlign": .string(side), "focusX": .number(0.45), "focusWidth": .number(0.3), "format": .string(format)]) { $1 }
                let active = FocusPlacement.box(.active, look), next = FocusPlacement.box(.next, look)
                #expect(active.width == 0.3 && next.x > active.x + active.width && next.x < active.x + active.width + 0.05 && abs(next.x + next.width - 0.97) < 1e-9)
            }
        }
    }

    @Test func aPortraitPictureHasTheSameLetters() {
        let wide = FocusPlacement.box(.active, settings), tall = FocusPlacement.box(.active, settings.merging(["format": .string("portrait")]) { $1 })
        #expect(wide.width == tall.width && abs(wide.height * 1080 - tall.height * 1920) < 1e-6)
    }
}
