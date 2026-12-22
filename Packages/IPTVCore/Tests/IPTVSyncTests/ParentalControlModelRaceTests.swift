import Foundation
import Testing
@testable import IPTVSync

/// B-876 PR 4: verspätete Antworten, Freigaben und Kandidaten. Alle Fälle
/// halten die Operation mit einem steuerbaren Double an, schieben Hintergrund oder Abbruch dazwischen
/// und lassen sie dann weiterlaufen — ohne Zeitschlaf.
@MainActor
@Suite struct ParentalControlModelRaceTests {
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    @MainActor struct Rig {
        let store = PausingParentalControlStore()
        let auth = PausableAuthenticator()
        let model: ParentalControlModel

        init(existingPIN: String? = nil) throws {
            if let existingPIN {
                store.base.setPINRead(.found(try ParentalControlModelTests.record(for: existingPIN)))
            }
            model = ParentalControlModel(store: store, authenticator: auth, isOffered: true)
        }

        func storedPINIsValid(_ digits: String) -> Bool {
            guard case .found(let record) = store.base.loadPINRecord() else { return false }
            return PINHasher.verify(ParentalControlModelRaceTests.pin(digits), against: record)
        }
    }

    // MARK: - Verspätete Antworten

    @Test(arguments: [false, true])
    func aLateVerifyDoesNotUndoBackgroundOrCancel(useCancel: Bool) async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.store.loadGate.arm()
        let pending = Task { await rig.model.verify(Self.pin("1234")) }
        await rig.store.loadGate.waitUntilEntered()
        if useCancel { rig.model.cancelPendingAuthorizations() } else { rig.model.appEnteredBackground() }
        rig.store.loadGate.release()
        #expect(await pending.value == .notAvailable)
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
        #expect(!rig.model.hasChangeAuthorization)
    }

    @Test func aLatePINSaveNeverOpensALockedSession() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("4711"), purpose: .setUp) == .ready)
        rig.store.saveGate.arm()
        let pending = Task { await rig.model.confirmNewPIN(Self.pin("4711")) }
        await rig.store.saveGate.waitUntilEntered()
        rig.model.appEnteredBackground()
        rig.store.saveGate.release()
        #expect(await pending.value == .notAllowed)
        // Geschrieben ist geschrieben: Die PIN existiert, die Sitzung bleibt aber gesperrt.
        #expect(rig.storedPINIsValid("4711"))
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
    }

    @Test func aLateDeviceOwnerAnswerIsDropped() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.auth.pauseAuthentication()
        let pending = Task { await rig.model.authenticateDeviceOwner(reason: "Test") }
        while !rig.auth.isAuthenticationPending { await Task.yield() }
        rig.model.cancelPendingAuthorizations()
        rig.auth.releaseAuthentication()
        #expect(await pending.value == .cancelled)
        #expect(!rig.model.hasDeviceOwnerAuthorization)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .replace) == .notAllowed)
        #expect(rig.storedPINIsValid("1234"))
    }

    @Test func aRevokedAuthorizationIsRecheckedAfterThePasscodeLookup() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        rig.auth.pausePasscodeCheck()
        let pending = Task { await rig.model.beginNewPIN(Self.pin("5678"), purpose: .replace) }
        while !rig.auth.isPasscodeCheckPending { await Task.yield() }
        rig.model.appEnteredBackground()
        rig.auth.releasePasscodeCheck()
        #expect(await pending.value == .notAllowed)
        #expect(!rig.model.hasPendingCandidate)
        #expect(rig.storedPINIsValid("1234"))
    }

    @Test func aRevokedAuthorizationIsRecheckedRightBeforeSaving() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.authenticateDeviceOwner(reason: "Test") == .succeeded)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .replace) == .ready)
        rig.auth.pausePasscodeCheck()
        let pending = Task { await rig.model.confirmNewPIN(Self.pin("5678")) }
        while !rig.auth.isPasscodeCheckPending { await Task.yield() }
        rig.model.cancelPendingAuthorizations()
        rig.auth.releasePasscodeCheck()
        #expect(await pending.value == .notAllowed)
        #expect(rig.storedPINIsValid("1234"))
        #expect(!rig.storedPINIsValid("5678"))
    }

    // MARK: - Freigabe und Kandidat, keine PIN im Ablauf

    @Test(arguments: [false, true])
    func backgroundAndCancelDiscardChangeAuthorizationAndCandidate(useCancel: Bool) async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234"), grantsChange: true) == .verified)
        #expect(rig.model.hasChangeAuthorization)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .change) == .ready)
        #expect(rig.model.hasPendingCandidate)
        if useCancel { rig.model.cancelPendingAuthorizations() } else { rig.model.appEnteredBackground() }
        #expect(!rig.model.hasChangeAuthorization)
        #expect(!rig.model.hasPendingCandidate)
        #expect(await rig.model.confirmNewPIN(Self.pin("5678")) == .notAllowed)
        #expect(rig.storedPINIsValid("1234"))
        #expect(!rig.storedPINIsValid("5678"))
    }

    @Test func changingWithoutAFreshOldPINIsRefused() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .change) == .notAllowed)
        // Eine Prüfung ohne `grantsChange` (Entsperren) gibt das Ändern nicht frei.
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(await rig.model.beginNewPIN(Self.pin("5678"), purpose: .change) == .notAllowed)
    }

    @Test func aFailedOldPINCheckRevokesAnEarlierChangeAuthorization() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234"), grantsChange: true) == .verified)
        _ = await rig.model.verify(Self.pin("0000"), grantsChange: true)
        #expect(!rig.model.hasChangeAuthorization)
    }

    @Test func betweenTheTwoEntriesTheModelHoldsOnlyAHashedCandidate() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("7391"), purpose: .setUp) == .ready)
        var dumped = ""
        dump(rig.model, to: &dumped)
        #expect(!dumped.contains("7391"))
        #expect(rig.model.hasPendingCandidate)
        // Eine abweichende Bestätigung verbraucht den Kandidaten.
        #expect(await rig.model.confirmNewPIN(Self.pin("7392")) == .mismatch)
        #expect(!rig.model.hasPendingCandidate)
        #expect(rig.store.base.loadPINRecord() == .notFound)
        // Ohne neuen Kandidaten gibt es nichts zu bestätigen.
        #expect(await rig.model.confirmNewPIN(Self.pin("7391")) == .notAllowed)
    }

    @Test func theCandidateIsOneShotAndConfirmationSavesTheCandidateRecord() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("7391"), purpose: .setUp) == .ready)
        #expect(await rig.model.confirmNewPIN(Self.pin("7391")) == .saved)
        #expect(!rig.model.hasPendingCandidate)
        #expect(rig.storedPINIsValid("7391"))
        #expect(rig.model.session == .unlocked)
    }
}
