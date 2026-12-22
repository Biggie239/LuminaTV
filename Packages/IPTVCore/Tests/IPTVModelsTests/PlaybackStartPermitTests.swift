import Dispatch
import Foundation
import os
import Testing
import IPTVModels

/// Die Startfreigabe (B-907 PR 3b, D1): T14 und T14b.
///
/// **Namensliste dieser Datei:**
/// 1. `afterRevokeReturnsNoBodyRunsAnymoreEvenUnderLoad` (T14)
/// 2. `aBodyThatIsAlreadyRunningFinishesBeforeRevokeReturns` (T14)
/// 3. `aRevokedPermitRunsNoBodyAndReportsIt`
/// 4. `permitsIssuedAfterRevokeAreInvalid`
/// 5. `revokeIsIdempotent`
/// 6. `theUnconditionalPermitIsAlwaysValid`
/// 7. `aNestedPerformIfValidDoesNotHang` (T14b)
/// 8. `aPermitBelongsOnlyToTheStartOfItsOwnSource`
@Suite struct PlaybackStartPermitTests {

    /// **T14:** Nach der Rückkehr von `revoke()` läuft kein Körper mehr — auch nicht, wenn mehrere
    /// Threads in derselben Zeit pausenlos `performIfValid` rufen.
    @Test func afterRevokeReturnsNoBodyRunsAnymoreEvenUnderLoad() {
        for _ in 0..<50 {
            let source = PlaybackStartPermitSource()
            let permit = source.permit()
            let runs = OSAllocatedUnfairLock(initialState: 0)
            let stop = OSAllocatedUnfairLock(initialState: false)
            let group = DispatchGroup()
            for _ in 0..<4 {
                DispatchQueue.global().async(group: group) {
                    while !stop.withLock({ $0 }) {
                        permit.performIfValid { runs.withLock { $0 += 1 } }
                    }
                }
            }
            // Erst unter Last widerrufen: Mindestens ein Körper ist gelaufen.
            while runs.withLock({ $0 }) == 0 { sched_yield() }

            source.revoke()
            let atRevoke = runs.withLock { $0 }
            stop.withLock { $0 = true }
            group.wait()

            #expect(runs.withLock { $0 } == atRevoke, "Nach revoke() darf kein Körper mehr laufen.")
            #expect(permit.isValid == false)
        }
    }

    /// `revoke()` wartet auf einen Körper, der schon läuft: Danach ist dessen Wirkung vollständig.
    @Test func aBodyThatIsAlreadyRunningFinishesBeforeRevokeReturns() {
        let source = PlaybackStartPermitSource()
        let permit = source.permit()
        let entered = DispatchSemaphore(value: 0)
        let finished = OSAllocatedUnfairLock(initialState: false)
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            permit.performIfValid {
                entered.signal()
                Thread.sleep(forTimeInterval: 0.05)
                finished.withLock { $0 = true }
            }
        }
        entered.wait()

        source.revoke()

        #expect(finished.withLock { $0 }, "revoke() kehrt erst zurück, wenn der laufende Körper fertig ist.")
        group.wait()
    }

    @Test func aRevokedPermitRunsNoBodyAndReportsIt() {
        let source = PlaybackStartPermitSource()
        let permit = source.permit()
        #expect(permit.isValid)
        source.revoke()

        var ran = false
        let performed = permit.performIfValid { ran = true }

        #expect(performed == false)
        #expect(ran == false)
        #expect(permit.isValid == false)
        #expect(permit.isUnconditional == false)
    }

    @Test func permitsIssuedAfterRevokeAreInvalid() {
        let source = PlaybackStartPermitSource()
        source.revoke()
        #expect(source.permit().isValid == false)
    }

    @Test func revokeIsIdempotent() {
        let source = PlaybackStartPermitSource()
        let permit = source.permit()
        source.revoke()
        source.revoke()
        #expect(permit.isValid == false)
    }

    @Test func theUnconditionalPermitIsAlwaysValid() {
        let permit = PlaybackStartPermit.unconditional
        var ran = false
        #expect(permit.isUnconditional)
        #expect(permit.isValid)
        #expect(permit.performIfValid { ran = true })
        #expect(ran)
    }

    @Test func aPermitBelongsOnlyToTheStartOfItsOwnSource() {
        let first = PlaybackStartPermitSource()
        let second = PlaybackStartPermitSource()
        #expect(first.permit().isSameStart(as: first.permit()))
        #expect(!first.permit().isSameStart(as: second.permit()))
        #expect(!first.permit().isSameStart(as: .unconditional))
        #expect(PlaybackStartPermit.unconditional.isSameStart(as: .unconditional))
        // Auch ein widerrufener Start bleibt derselbe Start.
        let permit = first.permit()
        first.revoke()
        #expect(permit.isSameStart(as: first.permit()))
    }

    /// **T14b:** Ein verschachtelter Aufruf im Körper ist ein Vertragsbruch (L2), darf aber nicht
    /// hängen: Das rekursive Schloss ist das Netz. Den Widerruf im Körper gibt es nicht zu prüfen.
    @Test func aNestedPerformIfValidDoesNotHang() {
        let source = PlaybackStartPermitSource()
        let permit = source.permit()
        var innerRan = false

        let outer = permit.performIfValid {
            innerRan = permit.performIfValid {}
        }

        #expect(outer)
        #expect(innerRan)
    }
}
