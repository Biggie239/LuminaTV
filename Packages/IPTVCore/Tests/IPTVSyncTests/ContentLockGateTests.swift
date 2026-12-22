import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-876 PR 6: Der Sperrstand des Modells für die harte Grenze — `contentGate`, `lockSnapshot`,
/// die Brücke zu anderen Akteuren (`snapshotBox`) und die Zapp-Regel. Über das ganze Alphabet der
/// Sitzungszustände.
@MainActor
@Suite struct ContentLockGateTests {
    typealias Rig = ParentalControlModelTests.Rig

    private static let source = UUID()
    private static let adultKey = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "XXX")

    private func list(
        recognized: Bool = true, locked: Set<HiddenGroupKey> = [], channels: Set<LockedChannelKey> = []
    ) -> ContentLockList {
        ContentLockList(locksRecognizedAdult: recognized, lockedGroups: locked, lockedChannels: channels)!
    }

    // MARK: - Ohne Schalter und ohne PIN: strikt nichts

    @Test func buildGateOffIsAlwaysOpenAndOff() async throws {
        let rig = try Rig(offered: false, existingPIN: "1234")
        #expect(rig.model.contentGate == .open)
        #expect(rig.model.lockSnapshot == .off)
        await rig.model.load()
        #expect(rig.model.contentGate == .open)
        #expect(rig.model.snapshotBox.snapshot == .off)
    }

    @Test func noPINIsOpenEvenWithAnUnreadableList() async throws {
        let rig = try Rig()
        rig.store.setLockListRead(.unreadable)
        await rig.model.load()
        #expect(rig.model.session == .noPIN)
        #expect(rig.model.contentGate == .open)
        #expect(rig.model.lockSnapshot == .off)
    }

    // MARK: - Nicht geladen: nichts öffnet sich

    @Test func beforeLoadNothingOpens() throws {
        let rig = try Rig(existingPIN: "1234")
        #expect(rig.model.contentGate == .loading)
        #expect(rig.model.lockSnapshot == .lockEverything)
        #expect(rig.model.snapshotBox.snapshot == .lockEverything)
    }

    // MARK: - Gesperrt, offen, nicht lesbar

    @Test func lockedSessionWithListNeedsALookup() async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setLockListRead(.found(list(locked: [Self.adultKey])))
        await rig.model.load()
        #expect(rig.model.contentGate == .lookup)
        #expect(rig.model.lockSnapshot == .enforced(list(locked: [Self.adultKey])))
        #expect(rig.model.snapshotBox.snapshot == rig.model.lockSnapshot)
    }

    @Test func lockedSessionWithNothingToLockIsOpen() async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setLockListRead(.found(list(recognized: false)))
        await rig.model.load()
        #expect(rig.model.contentGate == .open)
    }

    @Test func unlockingOpensAndBackgroundLocksAgain() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        let before = rig.model.revision
        #expect(await rig.model.verify(ParentalPIN("1234")!) == .verified)
        #expect(rig.model.contentGate == .open)
        #expect(rig.model.lockSnapshot == .unlocked)
        #expect(rig.model.snapshotBox.snapshot == .unlocked)
        #expect(rig.model.revision > before)
        rig.model.appEnteredBackground()
        #expect(rig.model.contentGate == .lookup)
        #expect(rig.model.snapshotBox.snapshot == rig.model.lockSnapshot)
    }

    @Test func unreadableStoreFailsClosed() async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setPINRead(.unreadable)
        await rig.model.load()
        #expect(rig.model.session == .unavailable)
        #expect(rig.model.contentGate == .blocked)
        #expect(rig.model.snapshotBox.snapshot == .lockEverything)
    }

    @Test(arguments: [ParentalLockListHealth.unreadable, .unknownVersion])
    func unreadableOrTooNewListFailsClosedWhileLocked(health: ParentalLockListHealth) async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setLockListRead(health == .unreadable ? .unreadable : .unknownVersion(ContentLockList.currentVersion + 1))
        await rig.model.load()
        #expect(rig.model.lockListHealth == health)
        #expect(rig.model.contentGate == .blocked)
        #expect(rig.model.lockSnapshot == .lockEverything)
        // Nach der PIN gilt wie überall: offen.
        #expect(await rig.model.verify(ParentalPIN("1234")!) == .verified)
        #expect(rig.model.contentGate == .open)
    }

    // MARK: - Zapp-Regel

    @Test func zapTargetRuleOverAllSnapshots() {
        let locked = LockedChannelKey(sourceID: Self.source, kind: .live, streamID: "1")
        let other = LockedChannelKey(sourceID: Self.source, kind: .live, streamID: "2")
        let enforced = ContentLockSnapshot.enforced(list(channels: [locked]))
        #expect(ContentLockRules.allowsZapTarget(locked, snapshot: .off))
        #expect(ContentLockRules.allowsZapTarget(locked, snapshot: .unlocked))
        #expect(!ContentLockRules.allowsZapTarget(locked, snapshot: enforced))
        #expect(ContentLockRules.allowsZapTarget(other, snapshot: enforced))
        #expect(!ContentLockRules.allowsZapTarget(other, snapshot: .lockEverything))
        // Die Art gehört zur Identität: derselbe Wert als Film ist ein anderer Eintrag.
        let asMovie = LockedChannelKey(sourceID: Self.source, kind: .vod, streamID: "1")
        #expect(ContentLockRules.allowsZapTarget(asMovie, snapshot: enforced))
    }
}
