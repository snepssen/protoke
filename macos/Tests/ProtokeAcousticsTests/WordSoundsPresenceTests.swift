#if canImport(Accelerate)
import Foundation
import Testing
@testable import ProtokeAcoustics

struct WordSoundsPresenceTests {
    /// Every way of writing the sounds over the frames, added up one by one.
    private func brute(_ e: [[Double]], _ blank: [Double], _ keep: [Int], alike: (Int, Int) -> Bool) -> Double {
        let states = keep.count + 1
        var sum = 0.0
        for code in 0..<Int(pow(Double(states), Double(e.count))) {
            var c = code, path = [Int](), p = 0.0
            for t in e.indices { let s = c % states; c /= states; path.append(s); p += s == 0 ? blank[t] : e[t][keep[s - 1]] }
            // Repeated answers are one sound; alike neighbours need a pause between them.
            var read = [Int](), last = 0
            for s in path { if s != 0, s != last, !(last != 0 && s == last + 1 && alike(keep[last - 1], keep[s - 1])) { read.append(s) }; last = s }
            if read == Array(1..<states) { sum += exp(p) }
        }
        return log(sum)
    }

    @Test func withAndWithoutEqualsCountingEveryWay() {
        var seed: UInt64 = 7
        func next() -> Double { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Double(seed >> 40) / Double(1 << 24) }
        let e = (0..<6).map { _ in (0..<3).map { _ in -0.2 - 3 * next() } }, blank = (0..<6).map { _ in -0.2 - 3 * next() }
        let (gain, fit) = WordSoundsPhones.without(e, blank, [false, false, false]), full = brute(e, blank, [0, 1, 2]) { _, _ in false }
        #expect(abs(fit * 6 - full) < 1e-9)
        for (k, rest) in [[1, 2], [0, 2], [0, 1]].enumerated() { #expect(abs(gain[k] - (full - brute(e, blank, rest) { _, _ in false })) < 1e-9) }
        let twin = WordSoundsPhones.without(e, blank, [true, false, false])
        #expect(twin.fit < fit)
    }
}
#endif
