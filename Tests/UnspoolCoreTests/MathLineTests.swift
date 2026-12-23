import Testing
@testable import UnspoolCore

@Suite struct MathLineTests {
    @Test func sums() {
        #expect(MathLine.answer(before: "120*3") == "360")
        #expect(MathLine.answer(before: "rent 2400/12 ") == "200")
        #expect(MathLine.answer(before: "(2+3) × 4") == "20")
        #expect(MathLine.answer(before: "1,200 + 300") == "1,500")
        #expect(MathLine.answer(before: "10 / 4") == "2.5")
        #expect(MathLine.answer(before: "2^10") == "1024")
        #expect(MathLine.answer(before: "50 * 20%") == "10")
        #expect(MathLine.answer(before: "-3 + 5") == "2")
    }

    @Test func notSums() {
        #expect(MathLine.answer(before: "2026") == nil)
        #expect(MathLine.answer(before: "a ") == nil)
        #expect(MathLine.answer(before: "") == nil)
        #expect(MathLine.answer(before: "5 / 0") == nil)
        #expect(MathLine.answer(before: "3 +") == nil)
        #expect(MathLine.answer(before: "box") == nil)
    }
}
