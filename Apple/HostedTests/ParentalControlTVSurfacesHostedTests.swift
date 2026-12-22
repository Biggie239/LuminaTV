import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 5: Die reine Logik der Apple-TV-Flächen des Jugendschutzes, soweit sie in `Apple/Shared`
/// liegt (Ziffernfeld-Zustand, Ansagetexte, gemeinsamer Ablauf `ParentalPINSubmitter`). Die
/// tvOS-Views selbst prüft der protokollierte Fokusgang im tvOS-Simulator.
@Suite @MainActor struct ParentalControlTVSurfacesHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private func press(_ digits: [Int], on pad: inout ParentalDigitPadState, isWorking: Bool = false)
        -> [ParentalDigitPadState.Outcome] {
        digits.map { pad.press(.digit($0), isWorking: isWorking) }
    }

    private func makeModel() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: PasscodeAuthenticator(), isOffered: true
        )
        await model.load()
        return model
    }

    // MARK: - Ziffernfeld

    @Test func padCountsDigitsAndSubmitsExactlyTheFourthAndClearsAtOnce() throws {
        var pad = ParentalDigitPadState()
        let outcomes = press([1, 2, 3, 4], on: &pad)
        #expect(outcomes[0] == .progressed && outcomes[1] == .progressed && outcomes[2] == .progressed)
        #expect(outcomes[3] == .submit(try #require(ParentalPIN("1234"))))
        #expect(pad.count == 0)
    }

    @Test func padCountFollowsDigitsAndDeleteAndIgnoresDeleteOnEmpty() {
        var pad = ParentalDigitPadState()
        _ = pad.press(.delete, isWorking: false)
        #expect(pad.count == 0)
        _ = press([5, 6], on: &pad)
        #expect(pad.count == 2)
        _ = pad.press(.delete, isWorking: false)
        #expect(pad.count == 1)
        pad.clear()
        #expect(pad.count == 0)
    }

    @Test func padDiscardsEveryKeyWhileTheModelWorksAndDropsWhatWasTyped() {
        var pad = ParentalDigitPadState()
        _ = press([1, 2], on: &pad)
        for key in [ParentalPadKey.digit(3), .digit(4), .delete, .digit(0)] {
            #expect(pad.press(key, isWorking: true) == .discarded)
            #expect(pad.count == 0)
        }
        // Danach beginnt die Eingabe wieder bei null — es ist nichts übrig geblieben.
        let outcomes = press([9, 9, 9], on: &pad)
        #expect(outcomes.allSatisfy { $0 == .progressed })
        #expect(pad.count == 3)
    }

    @Test func padNeverRevealsDigitsInDescriptionMirrorOrAnnouncement() {
        var pad = ParentalDigitPadState()
        _ = press([7, 8], on: &pad)
        let shown = [String(describing: pad), String(reflecting: pad), "\(pad)"]
        var dumped = ""
        dump(pad, to: &dumped)
        for text in shown + [dumped, ParentalDigitPadState.progressText(count: pad.count)] {
            #expect(!text.contains("7") && !text.contains("8"))
        }
    }

    @Test func progressAnnouncementNamesCountAndLengthOnly() {
        for count in 0...3 {
            let text = ParentalDigitPadState.progressText(count: count)
            #expect(text.contains(String(count)))
            #expect(text.contains(String(ParentalPIN.length)))
        }
    }

    @Test func everyKeyHasASpokenLabel() {
        for value in 0...9 { #expect(ParentalPadKey.digit(value).spokenLabel == String(value)) }
        #expect(!ParentalPadKey.delete.spokenLabel.isEmpty)
    }

    // MARK: - Gemeinsamer Ablauf

    @Test func setUpRunsNewThenConfirmThenFinishesAndOpensTheSession() async throws {
        let model = await makeModel()
        let first = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .setUp, step: .new, model: model
        )
        #expect(first == .advance(.confirm))
        let second = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .setUp, step: .confirm, model: model
        )
        #expect(second == .transition(.finish))
        #expect(model.session == .unlocked)
        #expect(!model.hasPendingCandidate)
    }

    @Test func aDifferentConfirmationGoesBackToTheFirstNewEntryAndSavesNothing() async throws {
        let model = await makeModel()
        _ = await ParentalPINSubmitter.submit(try #require(ParentalPIN("2468")), mode: .setUp, step: .new, model: model)
        let result = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("1357")), mode: .setUp, step: .confirm, model: model
        )
        #expect(result == .transition(.step(.new, message: .mismatch)))
        #expect(model.session == .noPIN)
        #expect(!model.hasPendingCandidate)
    }

    @Test func aStoreFailureOnConfirmRestartsWithTheFirstNewEntry() async throws {
        let store = InMemoryParentalControlStore()
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        _ = await ParentalPINSubmitter.submit(try #require(ParentalPIN("2468")), mode: .setUp, step: .new, model: model)
        store.failNextWrite(with: .keychain(status: -25_300))
        let result = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .setUp, step: .confirm, model: model
        )
        #expect(result == .transition(.step(.new, message: .storeFailure)))
        #expect(model.session == .noPIN)
    }

    @Test func aLapsedAuthorizationReturnsToTheMatchingProof() async throws {
        let model = await makeModel()
        let set = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .setUp, step: .new, model: model
        )
        #expect(set == .advance(.confirm))
        model.cancelPendingAuthorizations()
        let result = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .setUp, step: .confirm, model: model
        )
        #expect(result == .transition(.afterLapse(mode: .setUp)))
        #expect(model.session == .noPIN)
    }

    @Test func unlockWithAWrongPINStaysWithAVisibleMessageAndTheRightOneFinishes() async throws {
        let model = await makeModel()
        _ = await ParentalPINSubmitter.submit(try #require(ParentalPIN("2468")), mode: .setUp, step: .new, model: model)
        _ = await ParentalPINSubmitter.submit(try #require(ParentalPIN("2468")), mode: .setUp, step: .confirm, model: model)
        model.appEnteredBackground()
        #expect(model.session == .locked)
        let wrong = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("0000")), mode: .unlock, step: .current, model: model
        )
        guard case .stay(let message) = wrong else {
            Issue.record("Falsche PIN muss auf dem Schritt bleiben")
            return
        }
        #expect(message == .wrongPIN(remainingFreeAttempts: 4))
        #expect(model.session == .locked)
        let right = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .unlock, step: .current, model: model
        )
        #expect(right == .finish)
        #expect(model.session == .unlocked)
    }

    @Test func changeAdvancesToTheNewEntryAfterTheOldPIN() async throws {
        let model = await makeModel()
        _ = await ParentalPINSubmitter.submit(try #require(ParentalPIN("2468")), mode: .setUp, step: .new, model: model)
        _ = await ParentalPINSubmitter.submit(try #require(ParentalPIN("2468")), mode: .setUp, step: .confirm, model: model)
        let result = await ParentalPINSubmitter.submit(
            try #require(ParentalPIN("2468")), mode: .change, step: .current, model: model
        )
        #expect(result == .advance(.new))
        #expect(model.hasChangeAuthorization)
    }
}
