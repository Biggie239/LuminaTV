import Foundation
import IPTVSync

/// **Darf dieser Kopf auf die Platte?** Anbieter liefern Bildadressen unverändert, und eine
/// Adresse wie `https://bilder.example/p.jpg?token=GEHEIM` oder `https://nutzer:passwort@…` darf
/// nicht in die Datei (ADR 0002). Die Prüfung ist streng und verändert nichts: Ist auch nur eine
/// Adresse nicht in Ordnung, wird für diesen Kopf nichts geschrieben — Routingdaten bleiben
/// unangetastet, der Kopf steht in der Sitzung weiter über das Memo.
///
/// Sie wird im Dateispeicher selbst aufgerufen (`CatalogHeroFileStore.write`), damit kein
/// Schreibweg an ihr vorbeiführt.
public enum CatalogHeroPersistence {
    /// - Returns: `true`, wenn jede Adresse jedes Platzes sauber ist.
    public static func isPersistable(_ slides: [CatalogHeroSlideModel]) -> Bool {
        slides.allSatisfy { slide in
            ([slide.posterURL] + addressFields(of: slide.target)).allSatisfy(isCleanAddress)
        }
    }

    /// Alle Adressfelder aller Fassungen, in allen drei Zielarten.
    static func addressFields(of target: CatalogHeroTarget) -> [String?] {
        switch target {
        case let .movie(versions), let .xtreamSeries(versions):
            versions.all.flatMap(\.addressFields)
        case let .m3uSeries(versions):
            versions.all.flatMap(\.addressFields)
        }
    }

    /// Sauber heißt: keine Adresse (`nil`, auch leer), oder über `URLComponents` lesbar, Schema
    /// `http`/`https`, ohne Benutzer, Passwort, Query (auch keine leere) und Fragment. Nicht nur
    /// `URL.host` ansehen: Das blendet `token:geheim@` aus.
    static func isCleanAddress(_ address: String?) -> Bool {
        guard let address, !address.isEmpty else { return true }
        guard let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil
        else { return false }
        return true
    }
}
