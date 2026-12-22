#if DEBUG
import Testing
import Foundation
import Synchronization
import Observation
@testable import IPTVModels

/// B-908 G1b (Plan §30.r.2.2 Regel 12, ÜV6): Der DEBUG-Wecker des Schreib-Tors. Die Suite läuft seriell: Der Öffner ist ein Zustand im Prozess.
@Suite(.serialized) struct TitleGroupingWriteGateWakeTests {
    /// Jeder Aufruf des einen Schreibwegs zählt die beobachtbare Generation und löst die Beobachtung aus; ein Lesen ohne Schreiben tut es nicht.
    @Test func derWeckerZaehltJedenSchreibwegUndLoestDieBeobachtungAus() {
        let previous = TitleGroupingReleaseGate.debugWriteRawValue
        defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
        let wake = TitleGroupingReleaseGate.debugWriteWake
        let start = wake.generation
        let fired = Mutex(0)
        withObservationTracking {
            _ = wake.generation
        } onChange: {
            fired.withLock { $0 += 1 }
        }
        _ = TitleGroupingReleaseGate.snapshot
        #expect(fired.withLock { $0 } == 0, "Lesen weckt nicht")
        TitleGroupingReleaseGate.setDebugWriteOverride(true)
        #expect(fired.withLock { $0 } == 1)
        #expect(wake.generation == start + 1)
        TitleGroupingReleaseGate.setDebugWriteOverride(true)
        #expect(wake.generation == start + 2, "auch derselbe Wert zählt: Die Generation im Ladeschlüssel ändert sich")
    }

    /// Der Wecker trägt dieselbe Zahl wie die Generation des Tor-Snapshots, die die Aufträge festhalten.
    @Test func derWeckerGleichtDerGenerationImSnapshot() {
        let previous = TitleGroupingReleaseGate.debugWriteRawValue
        defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
        TitleGroupingReleaseGate.setDebugWriteOverride(false)
        let before = TitleGroupingReleaseGate.snapshot.generation
        let wakeBefore = TitleGroupingReleaseGate.debugWriteWake.generation
        TitleGroupingReleaseGate.setDebugWriteOverride(nil)
        #expect(TitleGroupingReleaseGate.snapshot.generation == before + 1)
        #expect(TitleGroupingReleaseGate.debugWriteWake.generation == wakeBefore + 1)
    }
}
#endif
