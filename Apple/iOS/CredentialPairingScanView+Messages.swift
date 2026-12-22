import SwiftUI
import IPTVPairing

// MARK: - Fehler-/Erfolgstexte (eigene Datei: SwiftLint zählt `file_length` je Datei — B-525 Task 6
// hat `CredentialPairingScanView.swift` selbst über die Grenze gebracht, deshalb wandert dieser
// bereits vorher bestehende, komplett eigenständige Block aus reinen Funktionen hierher; reine
// strukturelle Verschiebung, keine Verhaltensänderung, gleiches Muster wie die übrigen
// file_length-Aufteilungen im App-Bestand). Modul-intern (nicht `private extension`) — der Aufrufer
// `CredentialPairingScanView.swift` liegt in einer ANDEREN Datei; Swifts `fileprivate`/`private`
// wäre für ihn nicht erreichbar (SE-0169, wie bei `SourceEditView+Actions`).
extension CredentialPairingScanView {
    /// Bündelt die Fehler→Text-Zuordnung für `pair(with:)` an einem Ort (s. Kommentar dort). `nil`
    /// steht für `CancellationError` — die einzige Ausnahme, die KEINEN Fehlertext zeigt.
    static func failureMessage(for error: Error) -> String? {
        switch error {
        case PairingTransportError.timedOut:
            return String(localized:
                "Zeitüberschreitung — Apple TV nicht gefunden. Stelle sicher, dass beide Geräte im selben WLAN sind."
            )
        case PairingTransportError.localNetworkDenied:
            // W6: Hinweis + Weg zur Berechtigung statt eines endlosen stillen Suchens.
            return String(localized: """
                Bitte den lokalen Netzwerkzugriff für LuminaTV in Einstellungen › Datenschutz & \
                Sicherheit › Lokales Netzwerk erlauben.
                """
            )
        case PairingTransportError.notFound:
            return String(localized: "Apple TV nicht gefunden. Sind beide Geräte im selben WLAN?")
        case PairingSessionError.sessionMismatch:
            // O1: falscher Code oder eine inzwischen neu erzeugte TV-Sitzung („Neu anzeigen").
            return String(localized: "Falscher Code oder abgelaufene Sitzung — auf der Apple TV neu anzeigen.")
        case PairingSessionError.handshakeTimedOut:
            // Die Verbindung stand, aber die TV hat nie mit `.need`
            // geantwortet (s. `SenderCoordinator.run`-Doku) — eigener, klarer Wiederholungs-Hinweis
            // statt des generischen „Apple TV nicht gefunden" (das wäre hier irreführend, die
            // Verbindung war ja da).
            return String(localized: "Apple TV hat nicht geantwortet. Bitte erneut versuchen.")
        case is CancellationError:
            return nil
        default:
            return String(localized: "Übertragung fehlgeschlagen. Bitte erneut versuchen.")
        }
    }

    static func doneMessage(count: Int) -> String {
        switch count {
        case 0: return String(localized: "Nichts zu übertragen.")
        default: return CountedText.sourcesTransferred(count)
        }
    }
}
