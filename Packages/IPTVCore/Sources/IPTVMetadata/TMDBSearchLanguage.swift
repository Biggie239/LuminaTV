import Foundation
import IPTVModels

/// Die Sprache einer **Zweitsuche** bei TMDB (B-923): die Sprache, in der ein Katalogname
/// vorangestellt ist („DE - Zurück in die Zukunft"). Sie gilt ausschließlich für die Suchanfrage;
/// alle gespeicherten und angezeigten Daten bleiben in der Gerätesprache.
///
/// **Geschlossener Typ über eine Positivliste:** Nur Kürzel mit sicherer Zuordnung ergeben einen
/// Wert. `CA` (Kanada oder Katalanisch), `BE` (Belgien) und `AFR` sowie alles Unbekannte ergeben
/// `nil`, damit eine geratene Sprache nie eine Anfrage auslöst. Von außen entsteht ein Wert nur
/// über `init?(prefixOf:otherThan:)`; der Code bleibt ein bekannter, fester Satz Kleinbuchstaben.
struct TMDBSearchLanguage: Sendable, Equatable {
    /// TMDB-Sprachcode für den Parameter `language`.
    let code: String

    /// Kanonischer Präfixcode (`TitleSanitizer.prefixLanguageCode`) → TMDB-Sprachcode.
    private static let codes: [String: String] = [
        "DE": "de", "EN": "en", "FR": "fr", "ES": "es", "IT": "it", "TR": "tr", "AR": "ar",
        "NL": "nl", "PL": "pl", "RU": "ru", "PT": "pt", "NO": "no", "FI": "fi", "HU": "hu",
        "RO": "ro", "BG": "bg", "HR": "hr", "SR": "sr", "IS": "is",
        // Ländercodes mit eindeutiger Sprache.
        "SE": "sv", "SWE": "sv", "DK": "da", "GR": "el", "CZ": "cs", "AL": "sq", "ALB": "sq",
        "RS": "sr", "LAT": "es",
    ]

    private init(code: String) { self.code = code }

    /// - Returns: `nil`, wenn der Name kein Sprachpräfix trägt, das Kürzel keiner Sprache sicher
    ///   zugeordnet ist oder die Präfixsprache der Gerätesprache entspricht (dann hätte die
    ///   Erstsuche schon in dieser Sprache gesucht). Verglichen wird der Sprachteil vor dem Bindestrich.
    init?(prefixOf title: String, otherThan device: MetadataContentLanguage) {
        guard let prefix = TitleSanitizer.prefixLanguageCode(title),
              let code = Self.codes[prefix] else { return nil }
        let deviceLanguage = device.rawValue.split(separator: "-").first.map { $0.lowercased() } ?? ""
        guard code != deviceLanguage else { return nil }
        self.init(code: code)
    }
}
