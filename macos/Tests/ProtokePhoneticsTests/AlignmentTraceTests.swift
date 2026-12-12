@testable import ProtokePhonetics
import Testing

@Test func largeAlignmentTracePreservesEveryStepAndAdjacentValue() {
    var plain = AlignmentTrace(count: 11, byteBudget: 11)
    var packed = AlignmentTrace(count: 11, byteBudget: 6)
    for i in 0..<11 {
        plain[i] = UInt8(i % 6)
        packed[i] = UInt8(i % 6)
    }
    packed[6] = 4
    plain[6] = 4
    for i in 0..<11 {
        #expect(packed[i] == plain[i])
    }
}
