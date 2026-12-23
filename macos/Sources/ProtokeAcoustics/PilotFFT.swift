import Accelerate
import Foundation

/// Complex FFT factors with the same unnormalised forward transform as scipy.fft.
/// Bluestein keeps the reference bin geometry when the FFT length is not radix two.
final class PilotFFT {
    let count: Int
    let size: Int
    private let exponent: vDSP_Length
    private let setup: FFTSetup
    private var real: [Float]
    private var imaginary: [Float]
    private let cosine: [Float]
    private let sine: [Float]
    private let kernelReal: [Float]
    private let kernelImaginary: [Float]

    init(_ count: Int) {
        self.count = count
        let radixTwo = count.nonzeroBitCount == 1
        let target = radixTwo ? count : 2 * count - 1
        let bits = Int.bitWidth - (target - 1).leadingZeroBitCount
        let size = 1 << bits
        let exponent = vDSP_Length(bits)
        let setup = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2))!
        self.setup = setup
        self.exponent = exponent
        self.size = size
        real = .init(repeating: 0, count: size)
        imaginary = real
        if radixTwo {
            cosine = []
            sine = []
            kernelReal = []
            kernelImaginary = []
        } else {
            cosine = (0..<count).map { Float(cos(Double.pi * Double(($0 * $0) % (2 * count)) / Double(count))) }
            sine = (0..<count).map { Float(sin(Double.pi * Double(($0 * $0) % (2 * count)) / Double(count))) }
            var cr = real
            var ci = imaginary
            for i in 0..<count {
                cr[i] = cosine[i]
                ci[i] = sine[i]
                if i > 0 {
                    cr[size - i] = cr[i]
                    ci[size - i] = ci[i]
                }
            }
            Self.transform(&cr, &ci, setup, exponent, kFFTDirection_Forward)
            kernelReal = cr
            kernelImaginary = ci
        }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    private static func transform(_ re: inout [Float], _ im: inout [Float], _ setup: FFTSetup,
                                  _ exponent: vDSP_Length, _ direction: Int) {
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, exponent, FFTDirection(direction))
            }
        }
    }

    func forward(_ data: [Float]) {
        precondition(data.count <= count)
        let n = data.count
        let chirped = !cosine.isEmpty
        real.withUnsafeMutableBufferPointer { rp in
            imaginary.withUnsafeMutableBufferPointer { ip in
                for i in 0..<n {
                    rp[i] = chirped ? data[i] * cosine[i] : data[i]
                    ip[i] = chirped ? -data[i] * sine[i] : 0
                }
                for i in n..<size {
                    rp[i] = 0
                    ip[i] = 0
                }
            }
        }
        Self.transform(&real, &imaginary, setup, exponent, kFFTDirection_Forward)
        guard chirped else { return }
        real.withUnsafeMutableBufferPointer { rp in
            imaginary.withUnsafeMutableBufferPointer { ip in
                for i in 0..<size {
                    let r = rp[i]
                    let j = ip[i]
                    rp[i] = r * kernelReal[i] - j * kernelImaginary[i]
                    ip[i] = r * kernelImaginary[i] + j * kernelReal[i]
                }
            }
        }
        Self.transform(&real, &imaginary, setup, exponent, kFFTDirection_Inverse)
        let scale = 1 / Float(size)
        for i in 0..<count {
            let r = real[i]
            let j = imaginary[i]
            real[i] = (r * cosine[i] + j * sine[i]) * scale
            imaginary[i] = (j * cosine[i] - r * sine[i]) * scale
        }
    }

    @inline(__always) func power(_ i: Int) -> Float { real[i] * real[i] + imaginary[i] * imaginary[i] }

    /// The caller owns a different radix-two transform for the fixed YIN reference.
    func correlate(with reference: PilotFFT) {
        precondition(reference !== self && reference.size == size && size == count)
        real.withUnsafeMutableBufferPointer { rp in
            imaginary.withUnsafeMutableBufferPointer { ip in
                for i in 0..<size {
                    let a = reference.real[i], b = reference.imaginary[i]
                    let r = rp[i], j = ip[i]
                    rp[i] = a * r + b * j
                    ip[i] = a * j - b * r
                }
            }
        }
        Self.transform(&real, &imaginary, setup, exponent, kFFTDirection_Inverse)
    }

    @inline(__always) func correlation(_ i: Int) -> Double { Double(real[i]) / Double(size) }
}
