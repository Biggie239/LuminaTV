import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

@MainActor
@Suite struct ParentalControlModelLockListTests {
    typealias Rig = ParentalControlModelTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    @Test func switchesPersistAndNeedAnOpenSession() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        // Gesperrte Sitzung: keine Änderung.
        #expect(await rig.model.setLocksSettings(false) == false)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(await rig.model.setLocksSettings(false))
        #expect(await rig.model.setLocksRecognizedAdult(false))
        guard case .found(let stored) = rig.store.loadLockList() else {
            Issue.record("Liste fehlt")
            return
        }
        #expect(stored.locksSettings == false && stored.locksRecognizedAdult == false)
        #expect(rig.model.lockList == stored)
    }

    @Test func openAndCloseLockOfARecognizedGroupKeepOtherEntries() async throws {
        // `openLock`/`closeLock` schreiben nur in offener Sitzung (`canOfferLocking`), anders als das frühere „Freigeben“.
        let rig = try Rig(existingPIN: "1234")
        let locked = HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "Eigene")
        let recognized = HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "XXX")
        rig.store.setLockListRead(.found(ContentLockList(lockedGroups: [locked])!))
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        // Ersatz für „Freigeben“/„Wieder sperren“ (B-906 PR E): öffnen gibt die erkannte Kategorie frei, schließen
        // nimmt die Freigabe zurück; andere Einträge bleiben stehen.
        #expect(await rig.model.openLock(group: recognized, isRecognized: true))
        #expect(rig.model.lockList.exemptGroups == [recognized])
        #expect(rig.model.lockList.lockedGroups == [locked])
        #expect(await rig.model.closeLock(group: recognized, isRecognized: true))
        #expect(rig.model.lockList.exemptGroups.isEmpty)
        #expect(await rig.model.unlock(group: locked))
        #expect(rig.model.lockList.lockedGroups.isEmpty)
    }

    @Test func listWriteFailureKeepsShownStateUnchanged() async throws {
        let rig = try Rig()
        await rig.model.load()
        rig.store.failNextWrite(with: .keychain(status: -25_308))
        #expect(await rig.model.setLocksSettings(false) == false)
        #expect(rig.model.lockList.locksSettings)
    }

    @Test func settingsLockListCapIsRespected() async throws {
        let rig = try Rig(existingPIN: "1234")
        let full = Set((0..<ContentLockList.maxEntries).map {
            HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "G\($0)")
        })
        rig.store.setLockListRead(.found(ContentLockList(lockedGroups: full)!))
        await rig.model.load()
        // Offene Sitzung, sonst verweigerte `closeLock` aus einem anderen Grund als dem Deckel.
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        let extra = HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "Zu viel")
        #expect(await rig.model.closeLock(group: extra, isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .listFull)
        #expect(rig.model.lockList.lockedGroups.count == ContentLockList.maxEntries)
    }

    // MARK: - Sperren ohne PIN (B-922)

    @Test func withoutPINSwitchesShowOffAndAreNotEditable() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(!rig.model.hasPIN)
        #expect(!rig.model.displaysLocksRecognizedAdult)
        #expect(!rig.model.displaysLocksSettings)
        #expect(!rig.model.canEditLockSwitches)
        // Auch ein direkter Aufruf schreibt ohne PIN nichts.
        #expect(await rig.model.setLocksSettings(false) == false)
        #expect(await rig.model.setLocksRecognizedAdult(false) == false)
        #expect(rig.store.loadLockList() == .notFound)
    }

    @Test func withoutPINLockLogicStaysOff() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(rig.model.lockSnapshot == .off)
        #expect(rig.model.contentGate == .open)
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        #expect(rig.model.topShelfLocks == .off)
    }

    @Test func settingUpPINTurnsBothSwitchesOn() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.model.displaysLocksRecognizedAdult && rig.model.displaysLocksSettings)
        #expect(rig.model.canEditLockSwitches)
        #expect(rig.model.lockSnapshot == .unlocked)
        // Gesperrt (Hintergrund) greift die Standardliste mit beiden Sperren.
        rig.model.appEnteredBackground()
        guard case .enforced(let list) = rig.model.lockSnapshot else {
            Issue.record("Sperre greift nicht")
            return
        }
        #expect(list.locksRecognizedAdult && list.locksSettings)
    }

    @Test func settingUpPINOverridesEarlierOffListButKeepsOtherEntries() async throws {
        let rig = try Rig()
        let locked = HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "Eigene")
        let exempt = HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "XXX")
        rig.store.setLockListRead(.found(ContentLockList(
            locksRecognizedAdult: false, locksSettings: false, lockedGroups: [locked], exemptGroups: [exempt]
        )!))
        await rig.model.load()
        #expect(!rig.model.displaysLocksSettings)
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        let expected = ContentLockList(lockedGroups: [locked], exemptGroups: [exempt])!
        #expect(rig.model.lockList == expected)
        #expect(rig.store.loadLockList() == .found(expected))
    }

    @Test func failedListWriteOnSetupKeepsNoPINAndStoredList() async throws {
        let rig = try Rig()
        let stored = ContentLockList(locksRecognizedAdult: false, locksSettings: false)!
        rig.store.setLockListRead(.found(stored))
        await rig.model.load()
        rig.store.failNextWrite(with: .keychain(status: -25_300))
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .storeFailure)
        #expect(rig.model.session == .noPIN)
        #expect(rig.store.loadPINRecord() == .notFound)
        #expect(rig.store.loadLockList() == .found(stored))
        #expect(!rig.model.displaysLocksSettings)
    }

    @Test func existingPINKeepsStoredListUnchanged() async throws {
        let rig = try Rig(existingPIN: "1234")
        let stored = ContentLockList(locksRecognizedAdult: true, locksSettings: false)!
        rig.store.setLockListRead(.found(stored))
        await rig.model.load()
        #expect(rig.model.lockList == stored)
        #expect(rig.model.displaysLocksRecognizedAdult)
        #expect(!rig.model.displaysLocksSettings)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(rig.model.canEditLockSwitches)
        #expect(rig.model.displaysLocksRecognizedAdult)
        #expect(!rig.model.displaysLocksSettings)
        #expect(rig.store.loadLockList() == .found(stored))
    }

    @Test func changingPINNeverTouchesTheStoredList() async throws {
        let rig = try Rig(existingPIN: "1234")
        let stored = ContentLockList(locksRecognizedAdult: false, locksSettings: false)!
        rig.store.setLockListRead(.found(stored))
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234"), grantsChange: true) == .verified)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .change) == .ready)
        #expect(await rig.model.confirmNewPIN(Self.pin("5678")) == .saved)
        #expect(rig.model.lockList == stored)
        #expect(rig.store.loadLockList() == .found(stored))
    }

    @Test func lockedSessionAndUnreadableListAreNotEditable() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(!rig.model.canEditLockSwitches)
        rig.store.setLockListRead(.unreadable)
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(!rig.model.canEditLockSwitches)
    }
}
