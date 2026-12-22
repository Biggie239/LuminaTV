import Testing
@testable import IPTVSync

/// Automat „PIN-Eingabe von selbst öffnen" (Nachtrag 2026-11-18).
@Suite struct ParentalAutoPromptTests {
    /// Alle Bedingungen erfüllt, bis auf den Automaten selbst.
    private func prompts(
        _ automat: ParentalAutoPrompt,
        gate: ParentalSettingsGate = .locked,
        shown: Bool = true,
        entered: Bool = true,
        active: Bool = true,
        obstructed: Bool = false
    ) -> Bool {
        automat.shouldPrompt(
            gate: gate, isHostShown: shown, isEntered: entered, sceneIsActive: active, isObstructed: obstructed
        )
    }

    private func armed() -> ParentalAutoPrompt {
        var automat = ParentalAutoPrompt()
        automat.hostBecameShown()
        return automat
    }

    @Test func unarmedNeverPrompts() {
        #expect(!prompts(ParentalAutoPrompt()))
    }

    @Test func showingTheLockedSettingsPrompts() {
        #expect(prompts(armed()))
    }

    @Test(arguments: [ParentalSettingsGate.open, .loading, .unavailable])
    func onlyALockedGatePrompts(_ gate: ParentalSettingsGate) {
        #expect(!prompts(armed(), gate: gate))
    }

    @Test(arguments: 0..<4)
    func everyConditionIsNeeded(_ index: Int) {
        let automat = armed()
        let result = switch index {
        case 0: prompts(automat, shown: false)
        case 1: prompts(automat, entered: false)
        case 2: prompts(automat, active: false)
        default: prompts(automat, obstructed: true)
        }
        #expect(!result)
    }

    @Test func cancellingDoesNotReopen() {
        var automat = armed()
        automat.promptChanged() // geöffnet
        automat.promptChanged() // abgebrochen
        #expect(!prompts(automat))
    }

    @Test func hidingAndShowingArmsAgain() {
        var automat = armed()
        automat.promptChanged()
        automat.promptChanged()
        automat.hostBecameHidden()
        #expect(!prompts(automat))
        automat.hostBecameShown()
        #expect(prompts(automat))
    }

    /// Regression B-876 PR 6: Rückkehr aus dem Hintergrund, während ein anderer Tab vorn ist.
    @Test func backgroundWhileAnotherTabIsShownStaysQuiet() {
        var automat = armed()
        automat.hostBecameHidden()
        automat.enteredBackground()
        #expect(!prompts(automat, shown: false))
    }

    @Test func backgroundWhileSettingsAreShownPromptsOnReturn() {
        var automat = armed()
        automat.promptChanged()
        automat.promptChanged()
        automat.enteredBackground()
        #expect(!prompts(automat, active: false))
        #expect(prompts(automat))
    }

    @Test func backgroundWithAnOpenPromptThenCancelStaysQuiet() {
        var automat = armed()
        automat.promptChanged()
        automat.enteredBackground()
        automat.promptChanged()
        #expect(!prompts(automat))
    }

    @Test func loadingThenLockedPromptsWhileArmed() {
        let automat = armed()
        #expect(!prompts(automat, gate: .loading))
        #expect(prompts(automat, gate: .locked))
    }

    /// Apple TV: Der Tab wird schon beim Überstreichen gewählt; erst der Fokus im Inhalt öffnet.
    @Test func tvOSWaitsForFocusInTheContent() {
        var automat = armed()
        #expect(!prompts(automat, entered: false))
        #expect(prompts(automat, entered: true))
        automat.promptChanged()
        automat.promptChanged()
        // Der Fokus kehrt nach dem Abbrechen auf den Knopf zurück: kein neues Öffnen.
        #expect(!prompts(automat, entered: true))
    }

    @Test(arguments: [
        (true, DeviceBiometryKind.faceID, false, true, true),
        (true, .touchID, false, true, true),
        (true, .none, false, true, false),
        (false, .faceID, false, true, false),
        (true, .faceID, true, true, false),
        (true, .faceID, false, false, false),
    ])
    func biometricAutoStart(
        _ isUnlockStep: Bool, _ kind: DeviceBiometryKind, _ started: Bool, _ active: Bool, _ expected: Bool
    ) {
        #expect(ParentalAutoPrompt.shouldAutoStartBiometrics(
            isUnlockStep: isUnlockStep, kind: kind, alreadyStarted: started, sceneIsActive: active
        ) == expected)
    }
}
