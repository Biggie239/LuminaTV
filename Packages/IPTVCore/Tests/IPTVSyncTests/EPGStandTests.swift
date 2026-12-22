import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// **Der Baustein „Stand“** (B-905 PR 5d, Fix-Plan): feste Prüfreihenfolge und Fassungsordnung nach Happens-before.
@Suite struct EPGStandTests {
    private let base = EPGAskStamp(published: 10, local: 3, owner: 7, order: 0)

    /// T-S1: alle 32 Kombinationen folgen der festen Reihenfolge abgebrochen → ersetzt → Stand ersetzt → pausiert → Ereignis.
    @Test func theVerdictFollowsTheFixedOrder() {
        for mask in 0..<32 {
            let cancelled = mask & 1 != 0
            let superseded = mask & 2 != 0
            let replaced = mask & 4 != 0
            let inactive = mask & 8 != 0
            let overrun = mask & 16 != 0
            let now = EPGAskStamp(
                published: overrun ? 11 : 10, local: replaced ? 4 : 3, owner: superseded ? 8 : 7, order: 5
            )
            let verdict = EPGStandVerdict.judge(asked: base, now: now, isCancelled: cancelled, isActive: !inactive)
            let expected: EPGStandVerdict = if cancelled {
                .drop(.cancelled)
            } else if superseded {
                .drop(.superseded)
            } else if replaced {
                .drop(.replaced)
            } else if inactive {
                .drop(.inactive)
            } else if overrun {
                .askAgain(.overrun)
            } else {
                .current
            }
            #expect(verdict == expected, "Maske \(mask)")
        }
    }

    /// T-S2: Geschlossen ist die Epoche immer 0 — zwei Stempel unterscheiden sich nie, das Urteil ist immer `current`.
    @Test func closedGuardStampsNeverDiffer() {
        let closed = EPGConsumerGuard(isEnforced: false)
        let asked = EPGAskStamp(published: closed.epoch)
        ProgrammeGenerationEvents.post(sourceID: nil)
        let now = EPGAskStamp(published: closed.epoch)
        #expect(asked == now)
        #expect(EPGStandVerdict.judge(asked: asked, now: now, isCancelled: false, isActive: true) == .current)
    }

    private let versionA = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: nil))])
    private let versionB = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: UUID()))])

    @Test func theFirstVersionIsFirstAndTheSameIsSame() {
        var order = EPGVersionOrder()
        #expect(order.judge(versionA, askedAt: 0) == .first)
        order.remember(versionA)
        #expect(order.count == 1)
        #expect(order.judge(versionA, askedAt: 0) == .same)
        order.remember(versionA)
        #expect(order.count == 1, "dieselbe Fassung zählt nicht noch einmal")
    }

    @Test func aDifferentVersionAskedAfterTheAcceptanceIsNewer() {
        var order = EPGVersionOrder()
        order.remember(versionA)
        #expect(order.judge(versionB, askedAt: order.count) == .newer)
    }

    @Test func aDifferentVersionAskedBeforeTheAcceptanceIsUnordered() {
        var order = EPGVersionOrder()
        let askedEarly = order.count
        order.remember(versionA)
        #expect(order.judge(versionB, askedAt: askedEarly) == .unordered)
    }

    @Test func nilChangesNothing() {
        var order = EPGVersionOrder()
        #expect(order.judge(nil, askedAt: 0) == .same)
        order.remember(nil)
        #expect(order.count == 0)
        order.remember(versionA)
        order.remember(nil)
        #expect(order.count == 1)
        #expect(order.judge(nil, askedAt: 0) == .same)
    }

    @Test func afterForgetTheNextVersionIsFirstAgainAndTheCountKeepsRising() {
        var order = EPGVersionOrder()
        order.remember(versionA)
        order.forget()
        #expect(order.judge(versionB, askedAt: 0) == .first)
        order.remember(versionB)
        #expect(order.count == 2)
    }
}
