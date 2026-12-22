import Foundation

/// Geschlossene Fehlermenge des MDBList-Clients (B-909, ADR-0002-Muster).
///
/// **Der Schlüssel reist als Query-Parameter** (`apikey`) und kann deshalb in jeder Adresse und in
/// jedem rohen `URLError` stecken. Kein Fall trägt Text, eine Adresse oder einen rohen Fehler —
/// nur Codes. Ein abgebrochener Task bleibt `CancellationError` und wird nie hierher abgebildet.
public enum MDBListError: Error, Sendable, Equatable {
    /// HTTP 401: MDBList kennt den Schlüssel nicht (mehr). Kostet keinen Abruf.
    case unauthorized
    /// HTTP 403: Konto gesperrt oder Funktion nicht erlaubt. Am Titelabruf betrifft das nur diese Anfrage.
    case forbidden
    /// HTTP 429: Drosselung. `retryAfter` ist die genannte Wartezeit in Sekunden, `resetAt` die Rücksetzzeit
    /// aus einer gültigen `X-RateLimit-Reset`-Kopfzeile — **unabhängig** davon, ob Limit und Rest mitkamen —
    /// und `quota` der volle Stand, falls alle drei Kopfzeilen da und plausibel sind. „Tageslimit“ heißt:
    /// `resetAt` ist vorhanden.
    case rateLimited(retryAfter: TimeInterval?, resetAt: Date?, quota: MDBListQuota?)
    /// Jeder andere Status (400, 3xx, 5xx …), kaputtes JSON oder eine zu große Antwort.
    case badResponse
    /// Transportfehler. Nur der bereinigte `URLError`-Code — der rohe Fehler trägt die Adresse
    /// und damit den Schlüssel.
    case network(URLError.Code?)
}
