import Foundation
import SwiftData
import Synchronization
import IPTVModels

/// **Der Hintergrund im Koordinator** (B-905 PR 6b A-2, PR 9 §26.4): die Meldung der App, ihr Abbruch und das Lesen der
/// Epochen. Der Zustand selbst (`epochs`) steht im Koordinator.
extension EPGRefreshCoordinator {
    /// Der Zähler der **nicht getragenen** Wünsche. Getragene Aufrufer lesen `admissionEpoch(carried: true)`, nie diesen.
    public nonisolated var backgroundEpoch: UInt64 { epochs.withLock { $0.background } }
    /// **Die eine Hilfsfunktion „Epoche der Art“** (AO9-1): Einstieg, Schleife von „Alle jetzt“, Wunsch und Übergabe vergleichen
    /// hiergegen; Aufrufer merken sich beim Auslösen genau diesen Wert.
    public nonisolated func admissionEpoch(carried: Bool) -> UInt64 {
        epochs.withLock { carried ? $0.carried : $0.background }
    }

    /// Die App ging in den Hintergrund: Läufe enden, auch Handstarts (E-3). Die **Hintergrund-Epochen** steigen zuerst, damit
    /// nichts nachrückt, was vor dem Hintergrund ausgelöst wurde (A-2): kein weiteres Ziel eines Durchlaufs, kein
    /// verspäteter Folgeabruf.
    ///
    /// `ending: .uncarriedRuns` (B-905 PR 9): Ein Systemauftrag trägt. Es steigt nur der Hintergrund-Zähler, und es enden nur die
    /// **nicht getragenen** Läufe, Folgeaufträge und der Abgleich; getragene Wünsche und Läufe bleiben. `.allRuns` ist der heutige Weg.
    public func appDidEnterBackground(ending: EPGBackgroundEnd = .allRuns) {
        markBackground(ending: ending)
        applyBackgroundFloors()
    }

    /// **Der synchrone Teil** (AO9-4): hebt die Epochen an und merkt die Schwelle, unter der Läufe enden. Ohne Wartepunkt — der
    /// Ablauf-Handler des Systems ruft das, bevor er den Auftrag abschließt, sodass kein Wunsch mehr zugelassen wird, den iOS
    /// gleich einfröre. Der Abbruch selbst folgt in `applyBackgroundFloors()` auf dem Aktor.
    public nonisolated func markBackground(ending: EPGBackgroundEnd) {
        epochs.withLock { state in
            state.background &+= 1
            switch ending {
            case .uncarriedRuns:
                state.endUncarriedFloor = state.background
            case .allRuns:
                state.carried &+= 1
                state.endAllFloor = state.background
            }
        }
    }

    /// **Der Abbruch** (§26.4, AO9-2, AO9-10, AO9-11): zuerst die Folgeaufträge, deren Wunsch nicht mehr zugelassen ist, dann die
    /// Läufe, die **vor** der gemerkten Schwelle entstanden (ein Lauf danach bleibt), zuletzt der Abgleich. Idempotent und in
    /// der Reihenfolge mehrerer Meldungen beliebig: Der Endzustand ist derselbe.
    ///
    /// **Ein vorläufiger getragener Wunsch an einem nicht getragenen Lauf** (`.joinPending`) wird vor dem Widerruf in die
    /// Folgeaufträge verschoben (AO9-2): Die Übergabe gründet daraus den Nachfolger. Nur die nicht getragenen enden mit `nil`.
    public func applyBackgroundFloors() {
        let floors = epochs.withLock { ($0.endAllFloor, $0.endUncarriedFloor) }
        for target in Array(followUps.keys) {
            var kept: [EPGFollowUp] = []
            for followUp in followUps.removeValue(forKey: target) ?? [] {
                if mayProceed(followUp.request) {
                    kept.append(followUp)
                } else {
                    wishTargets[followUp.wish] = nil
                    followUp.continuation.resume(returning: nil)
                }
            }
            if !kept.isEmpty { followUps[target] = kept }
        }
        for job in Array(jobs.values) where job.createdAtEpoch < floors.0 || (!job.isCarried && job.createdAtEpoch < floors.1) {
            keepCarriedPendingWishes(of: job)
            endPendingWishes(of: job)
            cancel(job)
        }
        // Auch der Abgleich endet an der nächsten Schrittgrenze; eine vorgemerkte Wiederholung entfällt.
        reconcileRerun = false
        reconcileTask?.cancel()
    }
}
