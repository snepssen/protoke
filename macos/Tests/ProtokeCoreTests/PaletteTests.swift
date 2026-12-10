import Testing
@testable import ProtokeCore

@Test func seasonalThemeSetsLyricAndEqualiserRolesAndRetainsRandomisation() {
    var settings: StudioSettings = ["activeColors": .strings(["#FFFFFF"])]
    StudioPalette.select("christmas", in: &settings)

    #expect(settings["accent"] == .string("#FF676B"))
    #expect(settings["active"] == .string("#F4FFF5"))
    #expect(settings["inactive"] == .string("#9AADA2"))
    #expect(StudioPalette.equaliserColours(settings) == ["#FF676B", "#A6F2B2", "#F4FFF5", "#FFE1A0", "#9AADA2"])
    #expect(settings["activeColors"] == .strings(["#F4FFF5", "#A6F2B2", "#FFE1A0", "#CEF5ED"]))
}

@Test func customThemePreservesSwatchesAndExcludesReservedColoursFromRandomisation() {
    var settings: StudioSettings = [
        "accent": .string("#a7eaff"), "active": .string("#FFF5DC"), "inactive": .string("#FFD1EF"),
        "activeColors": .strings(["#FFFFFF"])
    ]
    StudioPalette.select("custom", in: &settings)

    #expect(settings["accent"] == .string("#a7eaff"))
    #expect(settings["activeColors"] == .strings(["#FFF5DC", "#A5F2D1"]))
    StudioPalette.updateSwatches(in: &settings, random: false)
    #expect(settings["activeColors"] == .strings([]))
}
