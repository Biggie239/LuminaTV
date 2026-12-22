import Foundation

/// Geschlossene Fehlermenge des TMDB-Clients für 2.0 (B-902, ADR-0002-Muster).
///
/// **Der Schlüssel reist als Query-Parameter** (`api_key`, wie in 1.1) und kann deshalb in jeder
/// Adresse und in jedem rohen `URLError` stecken. Kein Fall trägt Text, eine Adresse oder einen
/// rohen Fehler — nur Codes.
public enum TMDBError: Error, Sendable, Equatable {
    /// TMDB weist den Schlüssel zurück (HTTP 401 oder `status_code` 3, 7, 10). Vergeht nicht durch
    /// Warten und gehört nicht in einen Cooldown — der Aufrufer verwirft den Schlüssel und holt neu.
    case unauthorized
    /// HTTP 404 oder `status_code` 34: Den Titel beziehungsweise die Staffel gibt es nicht.
    case notFound
    /// HTTP 429: TMDB drosselt. `retryAfter` ist die vom Server genannte Wartezeit in Sekunden,
    /// falls er eine nennt. Zählt als Netzfehler, **nie** als „kein Treffer".
    case throttled(retryAfter: TimeInterval?)
    /// Anderer HTTP-Status, kaputtes JSON, zu große Antwort oder ein Fehler-Envelope.
    case badResponse
    /// Transportfehler. Nur der bereinigte `URLError`-Code — der rohe Fehler trägt die Adresse
    /// und damit den Schlüssel.
    case network(URLError.Code?)
}
