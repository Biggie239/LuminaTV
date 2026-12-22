import Foundation
import IPTVModels

/// Der Zustand der MDBList-Verbindung, wie die Einstellungen ihn zeigen (Plan 8.1).
public enum MDBListConnectionStatus: Sendable, Equatable {
    case notConnected
    /// Der Schlüsselbund war gerade nicht lesbar — keine Aussage, nichts anzeigen, nichts löschen.
    case unavailable
    case rejected
    /// - Parameters:
    ///   - quota: nur, wenn noch gültig (`resetAt` liegt in der Zukunft).
    ///   - pausedUntil: Ende einer laufenden Server-Pause.
    ///   - isDailyLimit: nur gesetzt, wenn zum `429` ein Kontingentstand mitkam.
    case connected(username: String?, quota: MDBListQuota?, pausedUntil: Date?, isDailyLimit: Bool)
}

/// Ausgang von `connect` — eine Zeile je Meldung der Tabelle in Plan 8.1.
public enum MDBListConnectOutcome: Sendable, Equatable {
    /// - Parameter username: bereinigt; `nil`, wenn MDBList keinen brauchbaren Namen lieferte.
    case connected(username: String?)
    /// Die Eingabe besteht die Prüfung nicht (leer, zu lang, unzulässige Zeichen). Kein Netz.
    case invalidInput
    /// `401`: „Dieser Schlüssel ist ungültig.“
    case invalidKey
    /// `403`: „MDBList lehnt diesen Schlüssel ab.“ — der Kontoabruf antwortet auf einen ungültigen Schlüssel mit
    /// `403` („Invalid API key“, gemessen 2026-11-23), der Titelabruf mit `401`; gesperrte Konten ebenfalls `403`.
    case accountRejected
    /// `429`: `until` aus `Retry-After`, sonst Rücksetzzeit, sonst +15 Minuten; „Tageslimit“ nur mit Kopfzeile.
    case rateLimited(until: Date?, isDailyLimit: Bool)
    /// Kein Netz, Zeitlimit, `5xx`, kaputte Antwort oder Abbruch: nichts wurde gespeichert.
    case unreachable
    /// Der Schlüsselbund hat das Speichern verweigert.
    case storageFailed
    /// Ein Katalog-Reset läuft (oder lief gerade an): Es wurde nichts gespeichert oder geändert. Später erneut
    /// versuchen.
    case resetInProgress
    /// Ein neuerer Vorgang (Trennen, weiteres Verbinden), ein Abbruch oder ein Reset kam dazwischen: Diese
    /// Antwort ist überholt, nichts wurde übernommen. Das Ergebnis ist **nicht anzuzeigen**; es gilt der
    /// Zustand des neueren Vorgangs.
    case superseded
}

/// Ausgang von `disconnect`.
public enum MDBListDisconnectOutcome: Sendable, Equatable {
    /// Der Schlüssel ist nachweislich entfernt. Die Wertungen sind ab jetzt unsichtbar — gelöscht, oder (bei einem
    /// Speicherfehler) durch den Merker verborgen, bis das Löschen bestätigt ist.
    case disconnected
    /// Der Schlüssel ließ sich nicht entfernen. Alles andere blieb unangetastet.
    case failed
    /// Ein Katalog-Reset läuft: nichts geändert, der Schlüssel bleibt.
    case resetInProgress
}

/// Ein Titel für Gleichzeitigkeit und Fehlerpause.
struct MDBListTitleKey: Hashable, Sendable {
    let tmdbID: Int
    let mediaType: TitleMediaType
}

/// **Der Vorgangsnachweis eines Titelabrufs:** Verbindungs-Epoche, Reset-Epoche und Abdruck des Schlüssels,
/// mit denen er begann. Er gilt nur, solange alle drei unverändert sind und keine Reset-Sperre und kein
/// ausstehendes Aufräumen besteht (`MDBListService.isCurrent`).
struct MDBListScope: Hashable, Sendable {
    let connectionEpoch: UInt64
    let resetEpoch: UInt64
    let fingerprint: String
}
