import Testing
import IPTVDesignSystem

@Suite struct RemovalFocusTests {
    @Test func unrelatedUpdateKeepsRequestUntilRemoval() {
        var focus = RemovalFocus()
        _ = focus.begin("a")
        #expect(focus.neighbour(from: ["a", "b"], to: ["a", "c", "b"], focused: "a") == nil)
        #expect(focus.neighbour(from: ["a", "c", "b"], to: ["c", "b"], focused: nil) == "c")
        #expect(focus.neighbour(from: ["a", "b"], to: ["b"], focused: nil) == nil)
    }

    @Test func failureThenLaterRemovalDoesNotMoveFocus() {
        var focus = RemovalFocus()
        let token = focus.begin("a")
        focus.failed(token)
        #expect(focus.neighbour(from: ["a", "b"], to: ["b"], focused: nil) == nil)
    }

    @Test func replacedAttemptAndNavigation() {
        var focus = RemovalFocus()
        let first = focus.begin("a")
        _ = focus.begin("a")
        focus.failed(first)
        #expect(focus.neighbour(from: ["b", "a"], to: ["b"], focused: nil) == "b")
        _ = focus.begin("a")
        focus.focusChanged("b")
        #expect(focus.neighbour(from: ["a", "b"], to: ["b"], focused: nil) == nil)
        _ = focus.begin("a")
        #expect(focus.neighbour(from: ["a", "b"], to: ["b"], focused: "b") == nil)
    }

    @Test func emptyAndMultipleRemovals() {
        var focus = RemovalFocus()
        _ = focus.begin("a")
        #expect(focus.neighbour(from: ["a"], to: [], focused: nil) == nil)
        _ = focus.begin("b")
        #expect(focus.neighbour(from: ["a", "b", "c", "d"], to: ["a", "d"], focused: nil) == "d")
    }

    @Test func pendingTargetDeliversOnceWhenFocusDroppedAndCancelsOnNavigation() {
        var focus = RemovalFocus()
        _ = focus.begin("p7")
        #expect(focus.neighbour(from: ["p7", "p8", "p9"], to: ["p8", "p9"], focused: nil) == "p8")
        #expect(focus.consumePendingTarget(focused: nil) == "p8")
        #expect(focus.consumePendingTarget(focused: nil) == nil)

        _ = focus.begin("p7")
        #expect(focus.neighbour(from: ["p7", "p8", "p9"], to: ["p8", "p9"], focused: nil) == "p8")
        #expect(focus.consumePendingTarget(focused: "p8") == nil)

        _ = focus.begin("p7")
        #expect(focus.neighbour(from: ["p7", "p8", "p9"], to: ["p8", "p9"], focused: nil) == "p8")
        focus.focusChanged("p9")
        #expect(focus.consumePendingTarget(focused: nil) == nil)
    }
}
