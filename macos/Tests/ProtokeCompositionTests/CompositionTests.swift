import Foundation
import Testing
@testable import ProtokeComposition

@Test func fractionalClockDoesNotDriftAndCuesSeek() throws {
    let json = """
    {"version":1,"width":1920,"height":1080,"duration":3600000000,"seed":4,
     "frameRate":{"numerator":60000,"denominator":1001},
     "layers":[{"kind":"image","asset":"art.png","curves":{"opacity":[{"time":0,"value":0},{"time":1000000,"value":1}]},
                "routes":[{"signal":"pulse","parameter":"opacity","combine":"add","amount":0.2},
                          {"signal":"pulse","parameter":"opacity","combine":"multiply","amount":1}]}],
     "cues":[{"word":0,"text":"écho","start":500000,"end":750000,"offset":0,"length":3}],
     "signals":[{"id":"pulse","stem":"vocals","feature":"amplitude","values":[{"time":0,"value":0.5}]}]}
    """
    let recipe = try JSONDecoder().decode(Composition.self, from: Data(json.utf8))
    try recipe.validate()
    #expect(recipe.frameRate.time(for: 60_000) == 1_001_000_000)
    for frame in [0, 1, 23, 1000, 10_000, 100_000] {
        let time = recipe.frameRate.time(for: frame)
        #expect(recipe.frameRate.frame(at: time) == frame)
    }
    #expect(recipe.frameRate.time(for: recipe.frameCount - 1) < recipe.duration)
    #expect(recipe.frameRate.time(for: recipe.frameCount) >= recipe.duration)
    #expect(recipe.activeCue(at: 600_000)?.activeText == "é")
    #expect(recipe.activeCue(at: 750_000) == nil)
    let layer = try #require(recipe.layers.first)
    #expect(abs(layer.value(.opacity, at: 500_000, signals: recipe.signalIndex) - 0.9) < 1e-12)
    #expect(abs(layer.value(.opacity, at: 100_000, signals: recipe.signalIndex) - 0.3) < 1e-12)
}

@Test func automationPatchKeepsTheClockAndBounds() throws {
    let source = """
    {"version":1,"width":1920,"height":1080,"duration":60000000,"seed":4,"automationIntensity":0.8,
     "frameRate":{"numerator":60,"denominator":1},
     "layers":[{"kind":"image","asset":"art.png","values":{"scale":1.1},
                "routes":[{"signal":"pulse","parameter":"scale","combine":"add","amount":2,"automated":true},
                          {"signal":"pulse","parameter":"scale","combine":"max","amount":1.8,"automated":true},
                          {"signal":"pulse","parameter":"exposure","combine":"replace","amount":8,"automated":true},
                          {"signal":"pulse","parameter":"scale","combine":"min","amount":1.3,"automated":true}]}],
     "signals":[{"id":"pulse","stem":"backing-vocals","stemID":"choir","feature":"energy",
                 "values":[{"time":0,"value":0},{"time":500000,"value":1}]}]}
    """
    let composition = try JSONDecoder().decode(Composition.self, from: Data(source.utf8))
    try composition.validate()
    let layer = try #require(composition.layers.first)
    let time = composition.frameRate.time(for: 30)
    #expect(time == 500_000)
    #expect(layer.value(.scale, at: time, signals: composition.signalIndex, intensity: 1) == 1.3)
    #expect(layer.value(.scale, at: time, signals: composition.signalIndex, intensity: 0) == 1.1)
    #expect(layer.value(.exposure, at: time, signals: composition.signalIndex, intensity: 1) == 0.65)
    #expect(layer.value(.scale, at: time, signals: composition.signalIndex, override: []) == 1.1)
    #expect(composition.signalIndex["pulse"]?.stemID == "choir")
}
