import Foundation
import SwiftUI
import IPTVSync

/// Die Abschlusswege des Resets — ausgelagert aus `AppResetController`, weil die Datei sonst
/// über das Längenlimit läuft.
///
/// **Drei Wege enden hier:** der bestätigte eigene Reset, der erfolgreiche ferngesteuerte Lauf
/// und das Aufgeben eines ferngesteuerten Laufs. Dass sie denselben Abschluss teilen, ist der
/// Punkt: Das Onboarding-Flag darf auf keinem von ihnen stehen bleiben.
@MainActor
extension AppResetController {
    /// Nutzer hat die Abschlussmeldung bestätigt (Plan 3.4 Erfolgspfad).
    func finishAfterSuccess() {
        finishIntoOnboarding()
    }

    /// Der gemeinsame Abschluss: zurück auf Start, ohne dass es einen zweiten Tipp braucht.
    ///
    /// Setzt das Onboarding-Flag EXPLIZIT zurück: Der Domain-Löschschritt selbst benachrichtigt
    /// `@AppStorage` oft nicht innerhalb derselben Sitzung, ein normaler `set()`-Aufruf dagegen
    /// zuverlässig. Die Generation lässt `AppEntryView` den kompletten Bootstrap-Baum neu
    /// aufbauen — frischer Artwork-/Metadaten-/CloudKit-Status, frischer Container-Zugriff.
    ///
    /// **Drei Wege enden hier** (B-743): der bestätigte eigene Reset,
    /// der erfolgreiche ferngesteuerte Lauf und das Aufgeben eines ferngesteuerten Laufs. Die
    /// beiden ferngesteuerten kommen ohne Erfolgskarte hierher — Entscheid 3 und 12. Vor allem
    /// aber darf das Onboarding-Flag auf keinem dieser Wege stehen bleiben: Ein Gerät, dessen
    /// Bestand halb weg ist, das aber weiter in die normale App startet, wäre schlimmer als
    /// jede Fehlermeldung.
    func finishIntoOnboarding() {
        // `activeScope` hier lesen, nicht vorher leeren: Ein aufgegebener lokaler Lauf
        // muss den Cloud-Latch noch in derselben Sitzung kippen (B-803).
        let completedLocalReset = activeScope == .ownLocal
        UserDefaults.standard.set(false, forKey: OnboardingGate.completedKey)
        currentEngine = nil
        participantsProvider = { Self.makeParticipants(importFlowController: nil) }
        retryAsSettingsStart = false
        importFlowForRefusal = nil
        storeUnavailableCount = 0
        if completedLocalReset {
            // Der Store wurde gerade lokal verworfen. Der unmittelbar folgende Bootstrap darf
            // deshalb nicht den für den alten Container eingefrorenen Cloud-Modus wiederverwenden.
            CloudKitSyncPreference.shared.disableForLocalReset()
        }
        activeScope = nil
        resetGeneration += 1
        clearRefusals()
        #if os(iOS)
        // Derselbe, bereits vorhandene Einstiegspfad wie beim normalen Start (`ensureStarted()`
        // ist idempotent) — kein neuer Download-Neuaufbau-Mechanismus. Die Registry ist jetzt
        // leer; ein bereits laufender Koordinator bedient sie so weiterhin korrekt, ein
        // inzwischen gestoppter baut hier frisch auf.
        DownloadService.shared.ensureStarted()
        #endif
        phase = .released
    }
}
