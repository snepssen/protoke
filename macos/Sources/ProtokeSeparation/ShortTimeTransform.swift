import Foundation
import ProtokeNumerics

/// The spectrogram an MDX-Net model works on, and the way back. Both channels
/// of a stereo signal go through one complex transform.
struct ShortTimeTransform {
    static let size = 6144, hop = 1024
    /// Three transforms of a third of the size.
    private let third = FourierTransform(size: size / 3)
    private let window: [Double]
    private let turns: [(re: Double, im: Double)]

    init() {
        window = (0..<Self.size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(Self.size)) }
        turns = (0..<Self.size).map { (cos(2 * .pi * Double($0) / Double(Self.size)), -sin(2 * .pi * Double($0) / Double(Self.size))) }
    }

    private func transform(_ re: inout [Double], _ im: inout [Double]) {
        let count = Self.size / 3
        var parts: [([Double], [Double])] = (0..<3).map { (part: Int) -> ([Double], [Double]) in
            let real: [Double] = (0..<count).map { re[3 * $0 + part] }
            let imaginary: [Double] = (0..<count).map { im[3 * $0 + part] }
            return (real, imaginary)
        }
        for part in 0..<3 {
            var (a, b) = parts[part]
            a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { third.forward(a.baseAddress!, $0.baseAddress!) } }
            parts[part] = (a, b)
        }
        for bin in 0..<Self.size {
            let k = bin % count, one = turns[bin], two = turns[2 * bin % Self.size]
            let (bRe, bIm, cRe, cIm) = (parts[1].0[k], parts[1].1[k], parts[2].0[k], parts[2].1[k])
            re[bin] = parts[0].0[k] + bRe * one.re - bIm * one.im + cRe * two.re - cIm * two.im
            im[bin] = parts[0].1[k] + bRe * one.im + bIm * one.re + cRe * two.im + cIm * two.re
        }
    }

    /// Values in the model's order: left real, left imaginary, right real, right imaginary, each `bins` × frames.
    func forward(_ left: ArraySlice<Float>, _ right: ArraySlice<Float>, bins: Int) -> [Float] {
        let length = left.count, frames = length / Self.hop + 1, half = Self.size / 2, plane = bins * frames
        var output = [Float](repeating: 0, count: 4 * plane), re = [Double](repeating: 0, count: Self.size), im = re
        for frame in 0..<frames {
            for i in 0..<Self.size {
                // The signal is mirrored at both ends.
                var place = frame * Self.hop + i - half
                if place < 0 { place = -place } else if place >= length { place = 2 * (length - 1) - place }
                re[i] = Double(left[left.startIndex + place]) * window[i]
                im[i] = Double(right[right.startIndex + place]) * window[i]
            }
            transform(&re, &im)
            for bin in 0..<bins {
                let mirror = (Self.size - bin) % Self.size, at = bin * frames + frame
                output[at] = Float((re[bin] + re[mirror]) / 2)
                output[plane + at] = Float((im[bin] - im[mirror]) / 2)
                output[2 * plane + at] = Float((im[bin] + im[mirror]) / 2)
                output[3 * plane + at] = Float((re[mirror] - re[bin]) / 2)
            }
        }
        return output
    }

    func inverse(_ values: UnsafeBufferPointer<Float>, bins: Int, frames: Int) -> (left: [Float], right: [Float]) {
        let half = Self.size / 2, plane = bins * frames, total = Self.size + (frames - 1) * Self.hop
        var left = [Double](repeating: 0, count: total), right = left, weight = left
        var re = [Double](repeating: 0, count: Self.size), im = re
        for frame in 0..<frames {
            for i in 0..<Self.size { re[i] = 0; im[i] = 0 }
            for bin in 0..<min(bins, half + 1) {
                let at = bin * frames + frame, edge = bin == 0 || bin == half
                let lRe = Double(values[at]), lIm = edge ? 0 : Double(values[plane + at])
                let rRe = Double(values[2 * plane + at]), rIm = edge ? 0 : Double(values[3 * plane + at])
                // Conjugated, so the forward transform goes backwards.
                re[bin] = lRe - rIm; im[bin] = -(lIm + rRe)
                if !edge { re[Self.size - bin] = lRe + rIm; im[Self.size - bin] = -(rRe - lIm) }
            }
            transform(&re, &im)
            for i in 0..<Self.size {
                let at = frame * Self.hop + i, scale = window[i] / Double(Self.size)
                left[at] += re[i] * scale
                right[at] -= im[i] * scale
                weight[at] += window[i] * window[i]
            }
        }
        let kept = half..<total - half
        return (kept.map { Float(left[$0] / weight[$0]) }, kept.map { Float(right[$0] / weight[$0]) })
    }
}
