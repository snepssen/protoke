import Foundation
import ProtokeNumerics

/// `face_expression.EyePerformance`: deterministic blinks for one song.
struct Blinks {
    private let spans: [(Double, Double)]

    init(duration: Double, seed: Int, every: Double) {
        let duration = pyMax(0, duration), every = pyMax(1.5, pyMin(every, 30))
        var state = UInt64(seed) & 0xFFFF_FFFF
        func next() -> Double {
            state = (1_103_515_245 &* state &+ 12345) & 0x7FFF_FFFF
            return Double(state) / Double(0x7FFF_FFFF)
        }
        var found: [(Double, Double)] = []
        var time = every * (0.25 + 0.55 * next())
        while time < duration {
            time += every * (0.42 + 1.567 * power(next(), 1.7))
            if time >= duration { break }
            found.append((time, pyMin(time + 0.16, duration)))
            if next() < 0.18 {
                let second = time + 0.16 + 0.14
                if second + 0.16 < duration { found.append((second, second + 0.16)); time = second }
            }
        }
        spans = found
    }

    func openness(_ time: Double) -> Double {
        guard let (start, end) = spans.first(where: { $0.0 <= time && time < $0.1 }) else { return 1 }
        let halved = (end - start) / 2, half = halved == 0 ? 1 : halved
        let closed = time < start + half ? (time - start) / half : (end - time) / half
        return pyMax(0, 1 - pyMin(1, closed))
    }
}
