import Foundation

/// Geschlossene Fehlermenge des IntroDB-Clients (B-907, ADR-0002-Muster).
///
/// Kein Fall trägt Text, eine Adresse, eine IMDb-Nummer oder einen rohen Fehler — die Adresse verriete,
/// welche Serie gerade läuft. Ein abgebrochener Task bleibt `CancellationError` und wird nie hierher
/// abgebildet.
public enum IntroDBError: Error, Sendable, Equatable {
    /// Die Adresse ließ sich nicht sicher bauen (Nachbedingung verletzt). Es wurde nichts gesendet.
    case invalidRequest
    /// HTTP 429. `retryAfter` ist die genannte Wartezeit in Sekunden, falls der Server sie als Zahl nannte.
    case rateLimited(retryAfter: TimeInterval?)
    /// Jeder andere Status (3xx, 5xx …), kaputtes JSON oder eine zu große Antwort.
    case badResponse
    /// Transportfehler. Nur der bereinigte `URLError`-Code.
    case network(URLError.Code?)
}
