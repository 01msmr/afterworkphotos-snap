import Testing
@testable import SnapCore

@Suite struct NameCarryOverTests {
    let fresh = ["a", "b", "c", "d", "e", "f"]

    @Test func nothingCarriedLeavesTheListAlone() {
        let r = NameCarryOver.apply(nil, to: fresh)
        #expect(r.names == fresh)
        #expect(r.index == 0)
    }

    @Test func blankCarriedLeavesTheListAlone() {
        let r = NameCarryOver.apply("  ", to: fresh)
        #expect(r.names == fresh)
        #expect(r.index == 0)
    }

    @Test func aNameInTheListIsSelectedThere() {
        let r = NameCarryOver.apply("d", to: fresh)
        #expect(r.names == fresh)
        #expect(r.index == 3)
    }

    @Test func matchingIgnoresCaseAndOuterSpace() {
        let r = NameCarryOver.apply(" D ", to: fresh)
        #expect(r.names == fresh)
        #expect(r.index == 3)
    }

    @Test func aNameNotInTheListGoesFirstAndIsSelected() {
        let r = NameCarryOver.apply("latticed light", to: fresh)
        #expect(r.names == ["latticed light"] + fresh)
        #expect(r.index == 0)
    }

    @Test func anEmptyListBecomesTheCarriedName() {
        let r = NameCarryOver.apply("latticed light", to: [])
        #expect(r.names == ["latticed light"])
        #expect(r.index == 0)
    }
}
