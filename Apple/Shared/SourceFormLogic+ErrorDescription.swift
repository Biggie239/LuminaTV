import Foundation
import IPTVModels
import IPTVSync

/// App-seitige Fortsetzung von `SourceFormLogic` (`IPTVSync`, B-765 dorthin verschoben) — nur
/// `errorDescription(for:)` bleibt bewusst hier: sie braucht `ActivityQuiesceReasonText.string(for:)`
/// (`ResetBlockedStartBanner.swift`), einen App-Layer-Text, der neben seinem SwiftUI-Pendant
/// (`key(for:) -> LocalizedStringKey`) stehen muss, damit die beiden Formen desselben Literals nie
/// auseinanderlaufen (B-738-Begründung dort). Ein Umzug dieser Funktion ins Paket hätte entweder
/// `ActivityQuiesceReasonText` gespalten oder `IPTVSync` eine SwiftUI-Abhängigkeit aufgezwungen —
/// beides außerhalb des B-765-Vertrags: Import (`SourceImporter`) und Kopplungs-Empfang
/// (`CredentialPairingStore`) rufen `errorDescription` nie auf, nur `isValidHTTPURL`.
extension SourceFormLogic {
    /// Sanitierter Fehlertext (ADR 0002 — kein `error.localizedDescription` roh anzeigen) —
    /// identisch zu `SourceEditView.errorDescription(for:)`.
    ///
    /// B-667: Der Rückfallzweig gab bis hierher `localizedDescription` weiter und damit fremden
    /// Text, der die Adresse samt Zugangsdaten tragen kann. Er kommt jetzt aus der gemeinsamen
    /// Positivliste, sonst neutral.
    ///
    /// B-738: `ActivityQuiesced` lief bis hierher ungeprüft in den generischen Fallback und zeigte
    /// „fremder Bereich <Zahl>" statt des eigentlichen Grunds (ein Reset läuft oder ist
    /// unvollständig) — derselbe, bereits abgenommene Satz wie in `ResetBlockedStartBanner`.
    static func errorDescription(for error: Error) -> String {
        if let quiesced = error as? ActivityQuiesced {
            return ActivityQuiesceReasonText.string(for: quiesced.reason)
        }
        // B-906 PR A: Das Tor war beim Beginn des Schreibauftrags zu; nichts wurde geändert.
        if error is ParentalSensitiveRefusal {
            return ParentalSensitiveArea.lockedWriteMessage
        }
        if let serviceError = error as? AddSourceServiceError {
            switch serviceError {
            case .emptyDisplayName:
                return String(localized: "Bitte einen Anzeigenamen eingeben.")
            }
        }
        return UserFacingErrorText.message(
            for: error,
            fallback: String(localized: "Die Quelle konnte nicht gespeichert werden.")
        )
    }
}
