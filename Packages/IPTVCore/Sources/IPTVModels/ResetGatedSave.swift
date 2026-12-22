import Foundation
import SwiftData

public extension ModelContext {
    /// Speichert, wenn kein Reset läuft — sonst wirft es `ActivityQuiesced` (B-728).
    ///
    /// **Das ist die Stelle, an der die Reset-Zusage getragen wird.** Alle Schreib-Trichter
    /// des Projekts sind aktor-isolierte Repositories mit genau einem `save()`; Einfügungen,
    /// Änderungen an gefetchten Objekten und Beziehungs-Anhänge laufen alle da hindurch.
    /// Eine Prüfung hier deckt deshalb Wege ab, die eine Aufzählung von Einfüge-Aufrufen
    /// nie sähe — `DownloadAttempt` etwa entsteht ausschließlich über einen Anhang an
    /// `OfflineDownload.attempts`.
    ///
    /// **Nicht hier verwenden:** `AppResetEngine` selbst. Sie löscht über eigene Kontexte
    /// und würde sich sonst selbst aussperren.
    ///
    /// **Vertrag am Aufrufer:** Zwischen dem Aufruf und der Entscheidung, die zu diesem
    /// Schreibvorgang führte, darf kein `await` liegen. Sonst prüft man einen Zustand und
    /// schreibt in einen anderen. Das verbleibende Fenster schließt `AppResetStep.sweep`.
    ///
    /// **Ablehnung lässt keine Mutation liegen.** Einfügen und Ändern passieren vor diesem
    /// Aufruf am selben Kontext. Ohne `rollback()` bliebe die Zeile im langlebigen Aktor
    /// und würde beim nächsten erfolgreichen Speichern nach der Freigabe festgeschrieben.
    func saveUnlessResetting() throws {
        do {
            try ResetGate.allowOrThrow()
            try save()
        } catch {
            rollback()
            throw error
        }
    }
}
