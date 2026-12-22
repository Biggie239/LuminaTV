import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// Wartezeiten und „PIN vergessen?" des Jugendschutz-Modells.
@MainActor
@Suite struct ParentalControlModelWaitAndForgotTests {
    typealias Rig = ParentalControlModelTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    // MARK: - Wartezeiten

    @Test func fifthWrongAttemptStartsWaitAndBlocksCorrectPIN() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        for expectedFree in [4, 3, 2, 1] {
            #expect(await rig.model.verify(Self.pin("0000")) == .wrong(remainingFreeAttempts: expectedFree, wait: nil))
        }
        #expect(await rig.model.verify(Self.pin("0000")) == .wrong(remainingFreeAttempts: 0, wait: 60))
        #expect(rig.model.waitUntil == rig.clock.date.addingTimeInterval(60))
        // Während der Wartezeit wird auch die richtige PIN nicht geprüft.
        rig.clock.advance(10)
        #expect(await rig.model.verify(Self.pin("1234")) == .waiting(50))
        rig.clock.advance(51)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(rig.store.loadAttemptState() == .notFound)
        #expect(rig.model.waitUntil == nil)
    }

    @Test func waitSurvivesRestartOfTheModel() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        for _ in 0..<5 { _ = await rig.model.verify(Self.pin("0000")) }
        rig.clock.advance(20)
        let clock = rig.clock
        let reborn = ParentalControlModel(
            store: rig.store, authenticator: rig.auth, isOffered: true, now: { clock.date }
        )
        await reborn.load()
        #expect(reborn.waitUntil == rig.clock.date.addingTimeInterval(40))
        #expect(await reborn.verify(Self.pin("1234")) == .waiting(40))
    }

    @Test func restartWaitIsPersistedWhenTimestampIsMissing() async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setAttemptRead(.found(PINAttemptState(failedAttempts: 5, lastFailure: nil)))
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .waiting(60))
        #expect(rig.store.loadAttemptState() == .found(
            PINAttemptState(failedAttempts: 5, lastFailure: rig.clock.date)
        ))
        // Ab dem nächsten Versuch läuft die Wartezeit normal ab, sie beginnt nicht erneut.
        rig.clock.advance(30)
        #expect(await rig.model.verify(Self.pin("1234")) == .waiting(30))
        rig.clock.advance(31)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
    }

    @Test func restartWaitIsPersistedWhenClockWentBack() async throws {
        let rig = try Rig(existingPIN: "1234")
        let future = rig.clock.date.addingTimeInterval(3_600)
        rig.store.setAttemptRead(.found(PINAttemptState(failedAttempts: 6, lastFailure: future)))
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .waiting(300))
        #expect(rig.store.loadAttemptState() == .found(
            PINAttemptState(failedAttempts: 6, lastFailure: rig.clock.date)
        ))
        rig.clock.advance(100)
        #expect(await rig.model.verify(Self.pin("1234")) == .waiting(200))
    }

    @Test func unreadableAttemptStateRefusesWithoutOpening() async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setAttemptRead(.unreadable)
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .storeUnreadable)
        #expect(rig.model.session != .unlocked)
    }

    @Test func uncountableWrongAttemptDoesNotOpenAnything() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.store.failNextWrite(with: .keychain(status: -25_308))
        #expect(await rig.model.verify(Self.pin("0000")) == .storeUnreadable)
        #expect(rig.model.session != .unlocked)
    }

    // MARK: - „PIN vergessen?"

    @Test func forgotFlowReplacesPINOnlyAfterDeviceOwnerAuthentication() async throws {
        let rig = try Rig(existingPIN: "1234")
        let key = HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Gesperrt")
        let list = ContentLockList(lockedGroups: [key])!
        rig.store.setLockListRead(.found(list))
        await rig.model.load()
        // Ohne Geräteprüfung kein Ersetzen.
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5678")
        ) == .notAllowed)
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        // Zwischen Prüfung und Speichern gilt die alte PIN.
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        rig.model.appEnteredBackground()
        // Der Hintergrund nimmt die Freigabe zurück.
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5678")
        ) == .notAllowed)
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5679")
        ) == .mismatch)
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5678")
        ) == .saved)
        #expect(rig.model.session == .unlocked)
        #expect(rig.store.loadLockList() == .found(list))
        #expect(await rig.model.verify(Self.pin("5678")) == .verified)
        #expect(await rig.model.verify(Self.pin("1234")) != .verified)
        // Die Freigabe gilt genau einmal.
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("9999"), confirmation: Self.pin("9999")
        ) == .notAllowed)
    }

    @Test func failedOrCancelledDeviceOwnerAuthenticationGrantsNothing() async throws {
        for result in [DeviceOwnerAuthenticationResult.cancelled, .failed, .unavailable] {
            let rig = try Rig(existingPIN: "1234")
            rig.auth.result = result
            await rig.model.load()
            #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == result)
            #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
                Self.pin("5678"), confirmation: Self.pin("5678")
            ) == .notAllowed)
            #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        }
    }

    @Test func forgotFlowRecoversFromUnreadablePINRecordAndResetsWait() async throws {
        let rig = try Rig()
        rig.store.setPINRead(.unreadable)
        rig.store.setAttemptRead(.found(PINAttemptState(failedAttempts: 8, lastFailure: rig.clock.date)))
        await rig.model.load()
        #expect(rig.model.session == .unavailable)
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("2468"), confirmation: Self.pin("2468")
        ) == .saved)
        #expect(rig.model.session == .unlocked)
        #expect(rig.model.waitUntil == nil)
        #expect(rig.store.loadAttemptState() == .notFound)
    }

    @Test func forgotFlowWithoutPasscodeIsRefused() async throws {
        let rig = try Rig(passcodeSet: false, existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        #expect(await rig.model.replacePINAfterDeviceOwnerAuthentication(
            Self.pin("5678"), confirmation: Self.pin("5678")
        ) == .passcodeRequired)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
    }
}
