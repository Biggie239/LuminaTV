import Foundation
import Testing
@testable import IPTVSync

/// B-876 PR 4: Commit-Punkt der PIN-Schreibvorgänge. Nur `clearAttemptState`
/// scheitert; Rückgabe, Modell, gültige PIN und das Verhalten nach einem Neustart müssen zusammenpassen.
@MainActor
@Suite struct ParentalControlModelCommitTests {
    typealias Rig = ParentalControlModelTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }
    static let failure = ParentalControlStoreError.keychain(status: -25_308)

    func restarted(_ rig: Rig) async -> ParentalControlModel {
        let clock = rig.clock
        let model = ParentalControlModel(
            store: rig.store, authenticator: rig.auth, isOffered: true, now: { clock.date }
        )
        await model.load()
        return model
    }

    func storedPINIsValid(_ rig: Rig, _ digits: String) -> Bool {
        guard case .found(let record) = rig.store.loadPINRecord() else { return false }
        return PINHasher.verify(Self.pin(digits), against: record)
    }

    @Test func setupReportsFailureAndChangesNothingWhenTheCounterCannotBeReset() async throws {
        let rig = try Rig()
        await rig.model.load()
        rig.store.failClearAttemptState(with: Self.failure)
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .storeFailure)
        #expect(rig.model.session == .noPIN)
        #expect(rig.store.loadPINRecord() == .notFound)
        #expect(await restarted(rig).session == .noPIN)
        // Danach klappt es.
        rig.store.failClearAttemptState(with: nil)
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.model.session == .unlocked)
        #expect(await restarted(rig).session == .locked)
    }

    @Test func forgotFlowKeepsTheOldPINAndLockoutWhenNothingWasCommitted() async throws {
        let rig = try Rig(existingPIN: "1234")
        let oldRecord = rig.store.loadPINRecord()
        rig.store.setAttemptRead(.found(PINAttemptState(failedAttempts: 8, lastFailure: rig.clock.date)))
        await rig.model.load()
        #expect(rig.model.waitUntil != nil)
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        rig.store.failClearAttemptState(with: Self.failure)
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5678")
        ) == .storeFailure)
        #expect(rig.store.loadPINRecord() == oldRecord)
        #expect(rig.model.session == .locked)
        // Der Wiederholversuch (Freigabe gilt noch) setzt den Zähler zurück und speichert.
        rig.store.failClearAttemptState(with: nil)
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5678")
        ) == .saved)
        #expect(rig.model.waitUntil == nil)
        #expect(rig.store.loadAttemptState() == .notFound)
        #expect(storedPINIsValid(rig, "5678"))
        #expect(!storedPINIsValid(rig, "1234"))
        // Nach einem Neustart blockiert die alte Sperrfrist die neue PIN nicht.
        let reborn = await restarted(rig)
        #expect(reborn.waitUntil == nil)
        #expect(await reborn.verify(Self.pin("5678")) == .verified)
    }

    @Test func changeWithAFailingCounterResetLeavesTheOldPINValid() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.store.failClearAttemptState(with: Self.failure)
        let result = await rig.model.changePIN(
            current: Self.pin("1234"), new: Self.pin("5678"), confirmation: Self.pin("5678")
        )
        #expect(result == .storeFailure)
        #expect(storedPINIsValid(rig, "1234"))
        #expect(!storedPINIsValid(rig, "5678"))
        let reborn = await restarted(rig)
        rig.store.failClearAttemptState(with: nil)
        #expect(await reborn.verify(Self.pin("1234")) == .verified)
    }

    @Test func removeWithAFailingCounterResetReportsFailureAndKeepsThePIN() async throws {
        let rig = try Rig(existingPIN: "1234")
        let list = try #require(ContentLockList(locksSettings: false))
        rig.store.setLockListRead(.found(list))
        await rig.model.load()
        rig.store.failClearAttemptState(with: Self.failure)
        #expect(await rig.model.removePIN(current: Self.pin("1234")) == .storeUnreadable)
        #expect(rig.model.hasPIN)
        #expect(storedPINIsValid(rig, "1234"))
        #expect(await restarted(rig).hasPIN)
        rig.store.failClearAttemptState(with: nil)
        #expect(await rig.model.removePIN(current: Self.pin("1234")) == .verified)
        #expect(rig.store.loadPINRecord() == .notFound)
        #expect(rig.store.loadLockList() == .found(list))
        #expect(await restarted(rig).session == .noPIN)
    }
}
