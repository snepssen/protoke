import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
import ProtokeNumerics
import Testing
@testable import ProtokeAcoustics

@Suite struct PortabilityTests {
    #if !(os(macOS) && arch(x86_64))
    /// Posteriors saved on one kind of Mac mean the same on another.
    @Test func halfFloatsMatchTheProcessor() {
        for bits in UInt16.min...UInt16.max {
            let own = HalfFloat.widen(bits), real = Float(Float16(bitPattern: bits))
            #expect(own == real || own.isNaN && real.isNaN)
        }
        for pattern in stride(from: UInt32.min, to: UInt32.max - 9973, by: 9973) {
            let value = Float(bitPattern: pattern)
            if !value.isNaN, HalfFloat.convert(value) != Float16(value).bitPattern { Issue.record("\(value)"); return }
        }
        for value: Float in [0, -0.0, 0x1p-24, 0x1p-25, 0x1.8p-24, 0x1p-14, 0x1.ffcp-15, 65_504, 65_519.996, 65_520, -.infinity] {
            #expect(HalfFloat.convert(value) == Float16(value).bitPattern)
        }
    }
    #endif

    @Test func powerIsTheSquaredSpectrum() {
        let size = 64, signal = (0..<size).map { sin(Double($0) * 0.7) + 0.25 * cos(Double($0 * $0)) }
        for (bin, power) in RealTransform(size: size).power(signal).enumerated() {
            var real = 0.0, imaginary = 0.0
            for (n, value) in signal.enumerated() {
                let angle = -2 * Double.pi * Double(bin * n % size) / Double(size)
                real += value * cos(angle); imaginary += value * sin(angle)
            }
            #expect(abs(power - (real * real + imaginary * imaginary)) < 1e-9)
        }
    }

    @Test func checksumsAreHexadecimal() {
        #expect(CoreMLPhonemeModel.hex(SHA256.hash(data: Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
