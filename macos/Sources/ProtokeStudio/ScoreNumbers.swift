import Foundation
import ProtokeNumerics

/// The arithmetic of a performance score. Curves have one value for each sixtieth of a second.
enum ScoreNumbers {
    static let rate = 60.0

    static func smoothstep(_ start: Double, _ end: Double, _ value: Double) -> Double {
        let part = min(1, max(0, (value - start) / (end - start)))
        return part * part * (3 - 2 * part)
    }

    /// Quick up, slow down. The song is known, so the rise ends on time instead of coming late.
    static func follow(_ values: [Double], _ attack: Double, _ release: Double) -> [Double] {
        guard var level = values.first else { return [] }
        let up = 1 - exp(-1 / (rate * max(attack, 1e-3))), down = 1 - exp(-1 / (rate * max(release, 1e-3)))
        let out = values.map { value -> Double in
            level += (value - level) * (value > level ? up : down)
            return level
        }
        let lead = pyRoundInt(attack * rate * 0.7)
        return lead > 0 ? Array(out.dropFirst(lead)) + [Double](repeating: out[out.count - 1], count: min(lead, out.count)) : out
    }

    /// A critically damped spring towards each value in turn. Place and speed both carry on when the goal moves.
    static func spring(_ goals: [Double], _ omega: Double) -> [Double] {
        guard var place = goals.first else { return [] }
        var speed = 0.0
        let decay = exp(-omega / rate)
        return goals.map { goal in
            defer {
                let offset = place - goal, term = speed + omega * offset
                place = goal + (offset + term / rate) * decay
                speed = (speed - omega * term / rate) * decay
            }
            return place
        }
    }

    /// `scipy.ndimage.gaussian_filter1d` with mirrored ends.
    static func blur(_ values: [Double], _ sigma: Double) -> [Double] {
        let n = values.count, reach = Int(4 * sigma + 0.5)
        guard n > 0, reach > 0 else { return values }
        var weights = (-reach...reach).map { exp(-0.5 * Double($0 * $0) / (sigma * sigma)) }
        let total = weights.reduce(0, +)
        for i in weights.indices { weights[i] /= total }
        func mirrored(_ i: Int) -> Int {
            let place = ((i % (2 * n)) + 2 * n) % (2 * n)
            return place < n ? place : 2 * n - 1 - place
        }
        let padded = (-reach..<n + reach).map { $0 >= 0 && $0 < n ? values[$0] : values[mirrored($0)] }
        return padded.withUnsafeBufferPointer { p in weights.withUnsafeBufferPointer { w in (0..<n).map { dot(p.baseAddress! + $0, w.baseAddress!, 2 * reach + 1) } } }
    }

    /// The mean of what lies within `seconds` to both sides, on a grid of `step`.
    static func around(_ values: [Double], _ seconds: Double, _ step: Double) -> [Double] {
        let reach = max(1, pyRoundInt(seconds / step)), n = values.count
        var sums = [0.0]
        sums.reserveCapacity(n + 1)
        for value in values { sums.append(sums[sums.count - 1] + value) }
        return (0..<n).map { i in
            let a = max(0, i - reach), b = min(n, i + reach + 1)
            return (sums[b] - sums[a]) / Double(b - a)
        }
    }

    static func runningSum(_ values: [Double]) -> [Double] {
        var sum = 0.0
        return values.map { sum += $0; return sum }
    }

    /// `numpy.gradient`.
    static func slope(_ values: [Double]) -> [Double] {
        let n = values.count
        guard n > 1 else { return values.map { _ in 0 } }
        return (0..<n).map { (i: Int) -> Double in
            if i == 0 { return values[1] - values[0] }
            if i == n - 1 { return values[n - 1] - values[n - 2] }
            return (values[i + 1] - values[i - 1]) / 2
        }
    }

    /// `scipy.signal.find_peaks` with a height, a prominence and a least distance.
    static func peaks(_ x: [Double], height: Double, prominence: Double, distance: Int) -> [Int] {
        var found: [Int] = [], i = 1
        while i < x.count - 1 {
            if x[i - 1] < x[i] {
                var ahead = i + 1
                while ahead < x.count - 1, x[ahead] == x[i] { ahead += 1 }
                if x[ahead] < x[i] { found.append((i + ahead - 1) / 2); i = ahead }
            }
            i += 1
        }
        found = found.filter { x[$0] >= height }
        var isKept = [Bool](repeating: true, count: found.count)
        for k in Array(found.indices).stablySorted({ x[found[$0]] < x[found[$1]] }).reversed() where isKept[k] {
            var j = k - 1
            while j >= 0, found[k] - found[j] < distance { isKept[j] = false; j -= 1 }
            j = k + 1
            while j < found.count, found[j] - found[k] < distance { isKept[j] = false; j += 1 }
        }
        return found.indices.filter { isKept[$0] }.map { found[$0] }.filter { peak in
            var left = x[peak], right = left, i = peak
            while i >= 0, x[i] <= x[peak] { left = min(left, x[i]); i -= 1 }
            i = peak
            while i < x.count, x[i] <= x[peak] { right = min(right, x[i]); i += 1 }
            return x[peak] - max(left, right) >= prominence
        }
    }

    static func correlation(_ a: ArraySlice<Double>, _ b: ArraySlice<Double>) -> Double {
        let ma = mean(a), mb = mean(b)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for (x, y) in zip(a, b) { ab += (x - ma) * (y - mb); aa += (x - ma) * (x - ma); bb += (y - mb) * (y - mb) }
        return ab / (aa * bb).squareRoot()
    }
}
