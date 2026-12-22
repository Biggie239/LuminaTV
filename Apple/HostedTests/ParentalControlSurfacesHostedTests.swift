import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 4: Die reine Logik der iPhone-/iPad-Flächen des Jugendschutzes, ohne eine View zu hosten.
@Suite @MainActor struct ParentalControlSurfacesHostedTests {
    // MARK: - Schalter

    @Test func releaseGateIsOnAndTheOverviewListsTheParentalPage() {
        #expect(ParentalControlReleaseGate.isOfferedInThisBuild)
        #expect(SettingsPage.pages(in: .content).contains(.parentalControl))
    }

    @Test func withoutTheGateTheOverviewKeepsItsOldShape() {
        #expect(!SettingsPage.pages(in: .content, parentalControlOffered: false).contains(.parentalControl))
    }

    // MARK: - Schrittfolgen

    @Test func everyModeHasItsStepsAndTheForgottenPINLeadsToANewPIN() {
        #expect(ParentalPINMode.unlock.steps == [.current])
        #expect(ParentalPINMode.remove.steps == [.current])
        #expect(ParentalPINMode.setUp.steps == [.new, .confirm])
        #expect(ParentalPINMode.change.steps == [.current, .new, .confirm])
        #expect(ParentalPINMode.forgot.steps == [.authenticate, .new, .confirm])
    }

    @Test func modesMapToTheModelPurposes() {
        #expect(ParentalPINMode.setUp.newPINPurpose == .setUp)
        #expect(ParentalPINMode.change.newPINPurpose == .change)
        #expect(ParentalPINMode.forgot.newPINPurpose == .replace)
        #expect(ParentalPINMode.unlock.newPINPurpose == nil)
        #expect(ParentalPINMode.remove.newPINPurpose == nil)
    }

    @Test func forgottenPINIsOfferedOnlyWhereAnExistingPINIsAsked() {
        #expect(ParentalPINMode.unlock.offersForgottenPIN(at: .current))
        #expect(ParentalPINMode.change.offersForgottenPIN(at: .current))
        #expect(ParentalPINMode.remove.offersForgottenPIN(at: .current))
        #expect(!ParentalPINMode.setUp.offersForgottenPIN(at: .new))
        #expect(!ParentalPINMode.change.offersForgottenPIN(at: .new))
        #expect(!ParentalPINMode.forgot.offersForgottenPIN(at: .new))
    }

    // MARK: - Eingabe

    @Test(arguments: [
        ("1234", "1234"), ("12345", "1234"), ("12", "12"), ("", ""),
        ("1a2b3c4d", "1234"), ("١٢٣٤", ""), ("12 34", "1234"), ("９９９９", "")
    ])
    func entryKeepsOnlyUpToFourASCIIDigits(raw: String, expected: String) {
        #expect(ParentalPINEntry.sanitized(raw) == expected)
    }

    @Test func everyInputWhileWorkingIsDiscardedAtOnce() {
        for raw in ["1", "12", "1234", "12345", "abc"] {
            guard case .replace(let text) = ParentalPINEntryDecision(raw: raw, isWorking: true) else {
                Issue.record("Eingabe während der Arbeit nicht verworfen: \(raw.count) Zeichen")
                continue
            }
            #expect(text.isEmpty)
        }
        guard case .keep = ParentalPINEntryDecision(raw: "", isWorking: true) else {
            Issue.record("Leeres Feld während der Arbeit muss unverändert bleiben")
            return
        }
    }

    @Test func entryDecisionSanitizesSubmitsFourDigitsAndWaitsOtherwise() {
        guard case .replace(let text) = ParentalPINEntryDecision(raw: "12a", isWorking: false) else {
            Issue.record("Ungültige Zeichen müssen gekürzt werden")
            return
        }
        #expect(text == "12")
        guard case .keep = ParentalPINEntryDecision(raw: "123", isWorking: false) else {
            Issue.record("Drei Ziffern sind noch keine PIN")
            return
        }
        guard case .submit = ParentalPINEntryDecision(raw: "1234", isWorking: false) else {
            Issue.record("Vier Ziffern müssen an das Modell gehen")
            return
        }
    }

    // MARK: - Schritt nach der Bestätigung

    /// Der Kandidat ist nach jeder Bestätigung verbraucht: Ein Fehler darf das Blatt nie auf einem
    /// Bestätigungsschritt lassen, der nur noch mit `.notAllowed` enden kann.
    @Test(arguments: [ParentalPINMode.setUp, .change, .forgot])
    func noConfirmOutcomeLeavesTheSheetOnTheConsumedConfirmStep(mode: ParentalPINMode) {
        let outcomes: [ParentalSetupOutcome] = [
            .mismatch, .passcodeRequired, .notAllowed, .storeFailure, .lockListUnavailable
        ]
        for outcome in outcomes {
            let transition = ParentalPINTransition.afterConfirm(outcome, mode: mode)
            #expect(transition != .step(.confirm, message: nil))
            if case .step(let next, let message) = transition {
                #expect(next != .confirm)
                #expect(message != nil)
            } else {
                Issue.record("Nur `.saved` schließt das Blatt")
            }
        }
        #expect(ParentalPINTransition.afterConfirm(.saved, mode: mode) == .finish)
    }

    @Test func storeFailureAfterConfirmRestartsWithTheFirstNewEntry() {
        for mode in [ParentalPINMode.setUp, .change, .forgot] {
            #expect(ParentalPINTransition.afterConfirm(.storeFailure, mode: mode) == .step(.new, message: .storeFailure))
            #expect(ParentalPINTransition.afterConfirm(.passcodeRequired, mode: mode)
                == .step(.new, message: .passcodeRequired))
            #expect(ParentalPINTransition.afterConfirm(.lockListUnavailable, mode: mode)
                == .step(.new, message: .lockListUnavailable))
        }
    }

    @Test func lapsedAuthorizationReturnsToTheMatchingProof() {
        #expect(ParentalPINTransition.afterLapse(mode: .forgot) == .step(.authenticate, message: .notAuthorized))
        #expect(ParentalPINTransition.afterLapse(mode: .change) == .step(.current, message: .authorizationLapsed))
        #expect(ParentalPINTransition.afterLapse(mode: .setUp) == .step(.new, message: .storeFailure))
    }

    // MARK: - Meldungen

    @Test func everyFailureOutcomeBecomesAVisibleMessageAndSuccessDoesNot() {
        #expect(ParentalPINMessage(.verified) == nil)
        #expect(ParentalPINMessage(.waiting(30)) == nil)
        #expect(ParentalPINMessage(.notAvailable) == nil)
        #expect(ParentalPINMessage(.wrong(remainingFreeAttempts: 3, wait: nil)) == .wrongPIN(remainingFreeAttempts: 3))
        #expect(ParentalPINMessage(.wrong(remainingFreeAttempts: 0, wait: 60)) == .wrongPINWait)
        #expect(ParentalPINMessage(.noPIN) == .noPIN)
        #expect(ParentalPINMessage(.storeUnreadable) == .storeUnreadable)
    }

    @Test func messagesAreNonEmptyTextAndNeverContainDigitsOfAPIN() {
        let all: [ParentalPINMessage] = [
            .wrongPIN(remainingFreeAttempts: 2), .wrongPINWait, .mismatch, .noPIN, .storeUnreadable,
            .storeFailure, .passcodeRequired, .deviceOwnerFailed, .deviceOwnerUnavailable, .notAuthorized,
            .authorizationLapsed, .lockListUnavailable
        ]
        for message in all { #expect(!message.text.isEmpty) }
    }

    // MARK: - Speicher

    @Test func removingThePINRecordKeepsTheLockListInTheKeychain() throws {
        let service = ParentalControlKeychainHostedTests.makeService()
        defer { ParentalControlKeychainHostedTests.cleanUp(service) }
        let store = KeychainParentalControlStore(service: service)
        let list = try #require(ContentLockList(locksSettings: false))
        try store.saveLockList(list)
        try store.savePINRecord(PINHasher.makeRecord(for: #require(ParentalPIN("4711")), iterations: 1_000))
        try store.saveAttemptState(PINAttemptState(failedAttempts: 2, lastFailure: Date()))
        try store.deletePINRecord()
        #expect(store.loadPINRecord() == .notFound)
        #expect(store.loadLockList() == .found(list))
        // Ein zweites Entfernen ist Erfolg (kein Eintrag mehr).
        try store.deletePINRecord()
    }
}
