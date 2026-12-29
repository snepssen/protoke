import Foundation
import ProtokeNumerics

/// Where the character's head goes: a figure eight whose corners fall on the beat, a sway, a nod, or stillness.
///
/// The path and its easing were measured on companion-forge's own vibing movement (`research/e56/DIRECTION.md`) and written anew here.
/// Mouth, eyes and expression are not its concern.
struct Choreography {
    enum Style: String, CaseIterable { case automatic, infinity, sway, nod, still }
    typealias N = ScoreNumbers

    /// Fractions of the frame, sixty a second: across, down, and size.
    let x, y, size: [Double]
    /// Radians: lean, and how far the face is turned aside and up, as the share of its plane that comes nearer.
    let roll, turn, lift: [Double]
    let light: [Double]

    /// Four tenths of a step at an even pace, the rest eased: it lands on the beat without stopping.
    static func landed(_ beats: Double) -> Double {
        let whole = beats.rounded(.down), part = beats - whole
        return whole + part * (0.4 + 0.6 * part * (3 - 2 * part))
    }

    /// Steps since the first beat. Above 150 beats a minute, two beats make a step; it goes back only well below that.
    static func steps(_ beats: [Double], _ periods: [Double], _ confidence: [Double]) -> [Double] {
        var divisor = 1.0, sum = 0.0
        return zip(periods, confidence).map { period, sure in
            defer { sum += 1 / divisor }
            if sure >= 0.29 {
                if period < (divisor == 1 ? 0.4 : 0.424) { divisor = 2 } else if period > 0.424 { divisor = 1 }
            }
            return sum
        }
    }

    /// - amount: how far it goes. 1 is the reach the owner accepted.
    /// - styles: one style for each moment; nil lets the music choose between sway and figure eight, as in the accepted looks.
    init(_ s: ScoreSignals, amount: Double = 1, reduced: Bool = false, styles: ((Double) -> Style)? = nil, narrowed: [Double]? = nil) {
        let time = s.time, beats = s.beats
        var phase = time.map { _ in 0.0 }
        if beats.count > 1 {
            let periods = beats.indices.map { $0 + 1 < beats.count ? beats[$0 + 1] - beats[$0] : s.period }
            phase = interpolate(time, beats, Self.steps(beats, periods, interpolate(beats, time, s.confidence)))
        }
        // Full music walks the figure eight, sparse music sways. A build holds back.
        var figure = zip(s.fullness, s.tension).map { N.smoothstep(0.35, 0.76, $0) * (1 - 0.56 * $1) }
        var nod = time.map { _ in 0.0 }, rest = time.map { _ in 1.0 }
        if let styles {
            for i in time.indices {
                switch styles(time[i]) {
                case .automatic: break
                case .infinity: figure[i] = 1
                case .sway: figure[i] = 0
                case .nod: figure[i] = 0; nod[i] = 1
                case .still: rest[i] = 0
                }
            }
            nod = N.spring(nod, 3.5)
        }
        let structure = N.spring(figure, 3.5)
        // It stops shortly before a change of the arrangement and lets the change arrive.
        var hush = time.map { _ in 1.0 }
        for accent in s.accents where accent.kind == .change {
            for i in max(0, Int((accent.time - 1.25) * N.rate))..<max(max(0, Int((accent.time - 1.25) * N.rate)), min(time.count, Int((accent.time + 0.9) * N.rate))) {
                let from = time[i] - accent.time
                hush[i] *= 1 - N.smoothstep(-1.25, -0.39, from) * (1 - N.smoothstep(-0.02, 0.83, from))
            }
        }
        // An uncertain beat, or little music, makes it small.
        let active = time.indices.map { N.smoothstep(0.19, 0.40, s.confidence[$0]) * N.smoothstep(0.08, 0.33, s.fullness[$0]) * hush[$0] * rest[$0] }
        let reach = N.spring(active, 5.2).map { $0 * (reduced ? 0.27 : 1) * amount }
        let angle = phase.map { Double.pi / 4 + Double.pi / 2 * Self.landed($0) }, slow = phase.map { Double.pi / 2 * Self.landed($0 / 2) }
        let across = time.indices.map { reach[$0] * ((1 - structure[$0]) * 0.60 * sin(slow[$0]) * (1 - nod[$0]) + structure[$0] * cos(angle[$0])) }
        let down = time.indices.map { i -> Double in
            let swaying = 0.33 * -cos(slow[i] * 2) * (1 - nod[i]) + 0.62 * -cos(Double.pi * Self.landed(phase[i])) * nod[i]
            return reach[i] * ((1 - structure[i]) * swaying + structure[i] * sin(2 * angle[i]))
        }
        let glance = N.spring(time.indices.map { s.pitch[$0] * 0.4 + 0.20 * sin(slow[$0]) * s.sung[$0] * rest[$0] }, 4)
        x = across.indices.map { 0.071 * across[$0] * (narrowed?[$0] ?? 1) }
        y = down.map { 0.049 * $0 }
        roll = across.map { 0.098 * $0 }
        turn = zip(across, glance).map { 0.105 * $0 + 0.031 * $1 }
        lift = zip(down, glance).map { 0.04 * $0 - 0.04 * $1 }
        size = zip(structure, reach).map { 0.96 + 0.035 * $0 * $1 }
        light = N.follow(s.sung, 0.11, 0.44).map { 0.88 + 0.16 * $0 }
    }
}
