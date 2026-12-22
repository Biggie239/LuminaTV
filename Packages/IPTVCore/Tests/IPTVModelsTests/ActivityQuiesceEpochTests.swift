import Testing
@testable import IPTVModels

/// Die Epoche der Sperre (B-902): Wer lange arbeitet, merkt sie sich beim Start und schreibt
/// nur, wenn sie unverändert ist.
@Suite struct ActivityQuiesceEpochTests {
    @Test func aFreshGateStartsAtZero() {
        #expect(ActivityQuiesce().epoch == 0)
    }

    @Test func everyEngageCountsUp() {
        let gate = ActivityQuiesce()

        gate.engage()
        #expect(gate.epoch == 1)
        gate.engage(.resetIncomplete)
        #expect(gate.epoch == 2, "auch ein erneutes Sperren zählt, selbst bei schon gesperrtem Tor")
    }

    @Test func releaseDoesNotCount() {
        let gate = ActivityQuiesce()
        gate.engage()
        let after = gate.epoch

        gate.release()

        #expect(gate.epoch == after)
        #expect(gate.mayStart())
    }

    @Test func anEngageAndReleaseInBetweenIsVisibleThroughTheEpoch() {
        let gate = ActivityQuiesce()
        let atStart = gate.epoch

        gate.engage()
        gate.release()

        #expect(gate.mayStart(), "das Tor ist wieder offen …")
        #expect(gate.epoch != atStart, "… aber der Reset dazwischen ist nicht verschwunden")
    }

    @Test func gatesAreIndependent() {
        let a = ActivityQuiesce()
        let b = ActivityQuiesce()

        a.engage()

        #expect(b.epoch == 0)
    }
}
