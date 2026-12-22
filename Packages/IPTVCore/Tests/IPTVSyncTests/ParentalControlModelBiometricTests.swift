import Foundation
import Testing
@testable import IPTVSync

/// Entsperren per Face ID / Touch ID (Nachtrag 2026-11-18): gleichwertig zur PIN, aber ohne
/// Nebenwirkung auf Zähler, Wartezeit und Freigaben.
@MainActor
@Suite struct ParentalControlModelBiometricTests {
    typealias Rig = ParentalControlModelTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    private func unlock(_ rig: Rig) async -> DeviceOwnerAuthenticationResult {
        await rig.model.unlockWithBiometrics(reason: "Test", fallbackTitle: "PIN")
    }

    @Test func successUnlocksTheLockedSession() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        let revision = rig.model.revision
        #expect(await unlock(rig) == .succeeded)
        #expect(rig.model.session == .unlocked)
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        #expect(rig.model.revision > revision)
        #expect(rig.model.snapshotBox.snapshot == .unlocked)
    }

    @Test func successInAnOpenSessionOnlyConfirms() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        let revision = rig.model.revision
        #expect(await unlock(rig) == .succeeded)
        #expect(rig.model.session == .unlocked)
        #expect(rig.model.revision == revision)
    }

    @Test(arguments: [DeviceOwnerAuthenticationResult.cancelled, .failed, .unavailable])
    func anythingButSuccessKeepsTheLock(_ result: DeviceOwnerAuthenticationResult) async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.auth.biometricResult = result
        #expect(await unlock(rig) == result)
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
    }

    @Test func successGrantsNoChangeOrReplaceAuthorization() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await unlock(rig) == .succeeded)
        #expect(!rig.model.hasChangeAuthorization)
        #expect(!rig.model.hasDeviceOwnerAuthorization)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .change) == .notAllowed)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .replace) == .notAllowed)
    }

    @Test func unlockDuringAWaitLeavesWaitAndCounterUntouched() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        for _ in 0..<5 { _ = await rig.model.verify(Self.pin("0000")) }
        let waitUntil = rig.model.waitUntil
        let attempts = rig.store.loadAttemptState()
        #expect(waitUntil != nil)

        #expect(await unlock(rig) == .succeeded)
        #expect(rig.model.session == .unlocked)
        #expect(rig.model.waitUntil == waitUntil)
        #expect(rig.store.loadAttemptState() == attempts)

        // Wieder gesperrt: Die PIN bleibt hinter der Wartezeit.
        rig.model.relock()
        rig.clock.advance(10)
        #expect(await rig.model.verify(Self.pin("1234")) == .waiting(50))
    }

    @Test func successDoesNotGrantFreshFreeAttempts() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        for _ in 0..<3 { _ = await rig.model.verify(Self.pin("0000")) }
        #expect(await unlock(rig) == .succeeded)
        rig.model.relock()
        // Der vierte Fehlversuch zählt als vierter, nicht als erster.
        #expect(await rig.model.verify(Self.pin("0000")) == .wrong(remainingFreeAttempts: 1, wait: nil))
    }

    @Test func noAuthenticatorCallWithoutSomethingToUnlock() async throws {
        let off = try Rig(offered: false, existingPIN: "1234")
        await off.model.load()
        #expect(await unlock(off) == .unavailable)
        #expect(await off.model.availableBiometry() == .none)

        let notLoaded = try Rig(existingPIN: "1234")
        #expect(await unlock(notLoaded) == .unavailable)
        #expect(await notLoaded.model.availableBiometry() == .none)

        let noPIN = try Rig()
        await noPIN.model.load()
        #expect(await unlock(noPIN) == .unavailable)
        #expect(await noPIN.model.availableBiometry() == .none)

        let unreadable = try Rig()
        unreadable.store.setPINRead(.unreadable)
        await unreadable.model.load()
        #expect(unreadable.model.session == .unavailable)
        #expect(await unlock(unreadable) == .unavailable)
        #expect(await unreadable.model.availableBiometry() == .none)

        for rig in [off, notLoaded, noPIN, unreadable] {
            #expect(rig.auth.biometricCalls == 0)
        }
    }

    @Test func availableBiometryFollowsTheDevice() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.availableBiometry() == .faceID)
        rig.auth.biometry = .touchID
        #expect(await rig.model.availableBiometry() == .touchID)
        rig.auth.biometry = .none
        #expect(await rig.model.availableBiometry() == .none)
    }

    @Test func aConformerWithoutBiometricsOffersNone() async {
        struct PasscodeOnly: DeviceOwnerAuthenticating {
            func isDevicePasscodeSet() async -> Bool { true }
            func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .succeeded }
        }
        let authenticator: any DeviceOwnerAuthenticating = PasscodeOnly()
        #expect(await authenticator.availableBiometry() == .none)
        #expect(await authenticator.authenticateWithBiometrics(reason: "Test", fallbackTitle: "PIN") == .unavailable)
    }
}

/// Verspätete Biometrie-Antworten (Muster der Race-Tests: anhalten, Widerruf dazwischen, weiter).
@MainActor
@Suite struct ParentalControlModelBiometricRaceTests {
    typealias Rig = ParentalControlModelRaceTests.Rig

    @Test(arguments: [true, false])
    func aLateAnswerAfterBackgroundOrCancelIsDropped(viaBackground: Bool) async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.auth.pauseAuthentication()
        let pending = Task { await rig.model.unlockWithBiometrics(reason: "Test", fallbackTitle: "PIN") }
        while !rig.auth.isAuthenticationPending { await Task.yield() }
        if viaBackground { rig.model.appEnteredBackground() } else { rig.model.cancelPendingAuthorizations() }
        rig.auth.releaseAuthentication()
        #expect(await pending.value == .cancelled)
        #expect(rig.model.session == .locked)
    }

    @Test func aParallelPINCheckIsRefusedWhileBiometricsRun() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.auth.pauseAuthentication()
        let pending = Task { await rig.model.unlockWithBiometrics(reason: "Test", fallbackTitle: "PIN") }
        while !rig.auth.isAuthenticationPending { await Task.yield() }
        #expect(await rig.model.verify(ParentalPIN("1234")!) == .notAvailable)
        rig.auth.releaseAuthentication()
        #expect(await pending.value == .succeeded)
        #expect(rig.model.session == .unlocked)
    }
}
