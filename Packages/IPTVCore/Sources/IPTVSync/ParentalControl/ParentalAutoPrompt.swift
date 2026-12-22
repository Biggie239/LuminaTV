import Foundation

/// **Wann das Einstellungen-Tor die PIN-Eingabe von selbst öffnet** (Nachtrag 2026-11-18). Reine
/// Entscheidung ohne Oberfläche, damit die Regeln ohne Hosting prüfbar sind.
///
/// Der Fehler aus B-876 PR 6 war ein Auslöser am **Erscheinen der Sperrseite**: Die Seite entsteht
/// nach jedem Hintergrund neu, auch wenn ihr Tab gar nicht sichtbar ist, und die Eingabe erschien über
/// fremden Tabs. Hier entscheidet deshalb ein kleiner Automat:
///
/// - **Scharf** wird er, wenn die Einstellungen sichtbar werden (`hostBecameShown`) oder die App in den
///   Hintergrund geht (`enteredBackground`) — dann ist bei der Rückkehr ein neuer Aufruf fällig.
/// - **Entschärft** wird er, sobald die Eingabe geöffnet oder geschlossen wird (`promptChanged`) und
///   wenn die Einstellungen verschwinden. Wer abbricht, bekommt die Eingabe nicht sofort wieder.
/// - `.inactive` ist **kein** Ereignis: Der Face-ID-Dialog macht die Szene kurz inaktiv; das darf
///   weder neu scharf schalten noch eine Schleife erzeugen.
public struct ParentalAutoPrompt: Sendable, Equatable {
    public private(set) var isArmed = false

    public init() {}

    public mutating func hostBecameShown() { isArmed = true }
    public mutating func hostBecameHidden() { isArmed = false }
    public mutating func enteredBackground() { isArmed = true }
    /// Die Eingabe wurde geöffnet oder geschlossen (auch per Knopf).
    public mutating func promptChanged() { isArmed = false }

    /// - Parameters:
    ///   - isHostShown: Die Einstellungen stehen vorn (richtiger Tab, Seite sichtbar).
    ///   - isEntered: Der Nutzer ist in den Einstellungen angekommen. Auf iPhone und iPad immer wahr;
    ///     auf Apple TV erst, wenn der Fokus aus der Tableiste in den Inhalt wandert (dort wechseln
    ///     Tabs schon beim bloßen Überstreichen).
    ///   - isObstructed: Etwas liegt schon darüber — die Eingabe selbst oder ein Vollbild (Import,
    ///     Quellwechsel).
    public func shouldPrompt(
        gate: ParentalSettingsGate,
        isHostShown: Bool,
        isEntered: Bool,
        sceneIsActive: Bool,
        isObstructed: Bool
    ) -> Bool {
        isArmed && gate == .locked && isHostShown && isEntered && sceneIsActive && !isObstructed
    }

    /// Ob das PIN-Blatt Face ID bzw. Touch ID von selbst startet: nur beim Entsperren, nur mit
    /// eingerichteter Biometrie, einmal je Blatt und nur im Vordergrund.
    public static func shouldAutoStartBiometrics(
        isUnlockStep: Bool, kind: DeviceBiometryKind, alreadyStarted: Bool, sceneIsActive: Bool
    ) -> Bool {
        isUnlockStep && kind != .none && !alreadyStarted && sceneIsActive
    }
}
