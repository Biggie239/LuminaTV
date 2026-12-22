import Foundation

public enum XtreamError: Error, Sendable {
    case authFailed
    /// Der Anbieter meldet den Zugang als abgelaufen (B-892) — `status` „Expired" oder `auth != 1`
    /// bei einem vergangenen `exp_date`. Eigener Fall, damit die Oberfläche nicht „Zugangsdaten
    /// abgelehnt" sagt, wenn nur das Abo verlängert werden muss. Bewusst ohne Nutzlast.
    case accountExpired
    /// Der Server beantwortet die Anmeldung mit 401 oder 404 (B-994). Manche Panels melden ungültige
    /// Zugangsdaten so statt mit `auth: 0`; ein 404 kann aber auch eine falsche Adresse bedeuten.
    /// Deshalb ein eigener Fall neben `authFailed`. Nur die Anmeldung wirft ihn.
    case loginNotAccepted
    case transport(Error)
    case decoding(Error)
    case invalidURL
}
