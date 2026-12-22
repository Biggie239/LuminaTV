import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// **Die Fabrik für den Quellen-Schreibtrichter** (B-906 PR A, Plan 9b). Alle Anlege-, Änderungs-,
/// Lösch- und Ersetzwege der App holen ihren `SourceMutationFunnel` hier — mit der frisch auswertbaren
/// Freigabe des Modells (`sourceWriteProceed`, auf dem Hauptakteur ausgewertet). Zeile, Secret und
/// Cache schreibt ausschließlich der Trichter im Paket; die App liest die Existenz nirgends nach.
@MainActor
enum SourceWriteJobs {
    /// Wer vom Löschen einer Quelle abhängt (B-907 PR 5b, Nachtrag K1: der Abschnitts-Dienst schließt die
    /// Quelle vor dem Löschen). Der Bootstrap setzt ihn je geladenem Container; ab Werk niemand. Wie
    /// `CatalogHeroStore.registered` ein prozessweit einmal gesetzter Verweis.
    static var deletionObserver: SourceDeletionObserver = .none

    static func funnel(
        parental model: ParentalControlModel, container: ModelContainer,
        store: any CredentialStoring = SourceCredentialStore.live()
    ) -> SourceMutationFunnel {
        SourceMutationFunnel(
            container: container, store: store, proceed: model.sourceWriteProceed, deletionObserver: deletionObserver
        )
    }
}

extension SourceUpdateResult {
    /// Sanitierter Text für jeden Ausgang außer Erfolg.
    var failureMessage: String {
        switch self {
        case .refused: ParentalSensitiveArea.lockedWriteMessage
        case .rollbackFailed: SourceCreateResult.rollbackFailureText
        case .updated, .sourceMissing, .failed: SourceCreateResult.failureText
        }
    }
}

extension SourceCreateResult {
    /// Sanitierter Text für ein gescheitertes oder verweigertes Anlegen.
    static var failureText: String { String(localized: "Die Quelle konnte nicht gespeichert werden.") }

    /// Nach einem Fehler ließ sich das Zurückrollen der Zugangsdaten nicht abschließen (Plan 9b, Zeile 11):
    /// Der Nutzer wird nicht im Glauben gelassen, es sei alles beim Alten.
    static var rollbackFailureText: String {
        String(localized: "Die Zugangsdaten konnten nicht sauber gespeichert werden. Bitte gib sie erneut ein.")
    }
}
