import Foundation
import Testing
@testable import IPTVSync

@Suite struct DiscoverLoadEpochTests {
    /// Die Sackgasse aus B-730 in ihrer eigentlichen Form: Der abgebrochene Lauf hat nichts
    /// geschrieben. Er darf weder den Rail-Neuaufbau auslösen noch die vorbereitete Startseite
    /// freigeben — sonst fiele das Wechsel-Vollbild auf einen Stand, den niemand gerendert hat.
    @Test func cancelledRunCountsAsNothing() {
        var state = DiscoverLoadEpoch()
        let epoch = state.begin()

        state.finish(epoch: epoch, didComplete: false)

        #expect(state.completedRuns == 0)
        #expect(state.hasCompletedRun == false)
    }

    /// Der Abbruch sperrt den Weg aber nicht dauerhaft: Der Nachfolger zählt normal.
    @Test func successorAfterCancelledRunStillCompletes() {
        var state = DiscoverLoadEpoch()
        state.finish(epoch: state.begin(), didComplete: false)

        state.finish(epoch: state.begin(), didComplete: true)

        #expect(state.completedRuns == 1)
        #expect(state.hasCompletedRun)
    }

    @Test func staleFinishDoesNotCompleteNewerEpoch() {
        var state = DiscoverLoadEpoch()
        let first = state.begin()
        let second = state.begin()

        state.finish(epoch: first, didComplete: true)
        #expect(state.currentEpoch == second)
        #expect(state.completedRuns == 0)

        state.finish(epoch: second, didComplete: true)
        #expect(state.completedRuns == 1)
    }

    @Test func repeatedFinishOfSameEpochCountsOnce() {
        var state = DiscoverLoadEpoch()
        let epoch = state.begin()

        state.finish(epoch: epoch, didComplete: true)
        state.finish(epoch: epoch, didComplete: true)

        #expect(state.completedRuns == 1)
    }

    @Test func finishOfZeroOnFreshStateChangesNothing() {
        var state = DiscoverLoadEpoch()
        #expect(state.currentEpoch == 0)

        state.finish(epoch: 0, didComplete: true)

        #expect(state.completedRuns == 0)
        #expect(state.hasCompletedRun == false)
    }

    /// `begin()` allein darf den laufenden Rail-Neuaufbau nicht abbrechen — die Task-Identität
    /// hängt an `completedRuns`, und die bewegt sich beim Start eines Laufs nicht.
    @Test func beginDoesNotAdvanceCompletedRuns() {
        var state = DiscoverLoadEpoch()

        _ = state.begin()
        #expect(state.completedRuns == 0)
        _ = state.begin()
        #expect(state.completedRuns == 0)
    }

    @Test func initialStateHasNothingToShow() {
        let state = DiscoverLoadEpoch()

        #expect(state.currentEpoch == 0)
        #expect(state.completedRuns == 0)
        #expect(state.hasCompletedRun == false)
    }

    /// Der leere abgeschlossene Lauf ist der B-710-Beleg: Eine Live-only-Quelle schreibt keine
    /// Sektionen, muss den Rail-Neuaufbau aber trotzdem anstoßen — sonst bleibt sie unsichtbar.
    @Test func completedEmptyRunStillAdvancesCompletedRuns() {
        var state = DiscoverLoadEpoch()

        state.finish(epoch: state.begin(), didComplete: true)

        #expect(state.completedRuns == 1)
        #expect(state.hasCompletedRun)
    }
}
