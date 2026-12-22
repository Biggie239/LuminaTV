import Foundation

/// Was von der TMDB-Anbindung der Version 1.1 übrig bleibt (B-822, PR 6) — **nur noch zwei Dinge,
/// und beide sind Rücksicht auf andere Geräte, kein Funktionscode.**
///
/// In den Versionen 1.2 bis 1.4 sprach die App nicht mit TMDB. Seit 2.0 gibt es wieder einen TMDB-
/// Client (`TMDBClient`) und einen zentral ausgelieferten Schlüssel (`TMDBKeyConfiguration`); eine
/// Nutzerschlüssel-Logik gibt es nicht mehr.
///
/// **1. Der Schlüsselbund-Eintrag des Nutzers wird nicht gelöscht.** Ein TMDB-Schlüssel, den der
/// Nutzer unter 1.1 hinterlegt hat, liegt auf iOS/iPadOS in der synchronisierbaren iCloud-Keychain.
/// Andere Geräte desselben Nutzers können noch 1.1 haben und brauchen ihn. Ihn hier zu entfernen
/// hieße, sie ohne Not zu beschädigen. `credentialRef` bleibt deshalb als Kennung, damit der
/// **Aufräum-Reset** (verwaiste Zugangsdaten) ihn ausdrücklich verschont (`AppResetController`,
/// `KeychainScopedDeletion`). **Der vollständige Reset („Alles löschen“) löscht ihn dagegen mit**,
/// wie schon in 1.1 — samt iCloud-Kopie, also auch für andere Geräte (Nutzerentscheid 2026-10-15:
/// „Alles löschen“ heißt alles). Nichts in der App liest oder schreibt ihn noch.
///
/// **2. Aufräumen der gerätelokalen Merker.** `removeLegacyDefaults(defaults:)` räumt die
/// `UserDefaults`-Werte weg, die 1.1 für TMDB angelegt hat. **Ausdrücklich nicht** dabei:
/// `tmdbVendAttestKeyID`. Das ist die Attest-Kennung dieser Installation beim Ausliefer-Dienst, und
/// der TMDB-Abholweg von 2.0 benutzt sie mit (`VendedKeyState.attestKeyIDDefaultsKey`). Ginge sie
/// verloren, müsste sich das Gerät ohne Not neu bescheinigen.
public enum LegacyTMDBKeychain {
    /// Fester, dokumentierter Keychain-Namespace-Ref des TMDB-Nutzerschlüssels aus 1.1 — ein
    /// einzelner, geräteweiter Eintrag. Bewusst kein `UUID(uuidString:)!`: Schlägt dieser Parse
    /// jemals fehl, ist das ein Tippfehler an dieser Konstante selbst, ein Programmierfehler und
    /// kein Laufzeitfall — daher hier (und nur hier) eine `preconditionFailure`.
    public static var credentialRef: UUID {
        guard let ref = UUID(uuidString: "A6E1F5A0-6C1B-4B7E-9E56-9C1D8B9F0A11") else {
            preconditionFailure("LegacyTMDBKeychain.credentialRef ist keine gültige UUID-Konstante.")
        }
        return ref
    }

    /// Alle `UserDefaults`-Schlüssel, die 1.0/1.1 für TMDB angelegt haben und die keine Version
    /// mehr liest: die frühere Anreicherungs-Auswahl (seit B-796 ohne Bedienweg), die Schlüssel-
    /// Generation sowie Zeitstempel und Frischedauer des TMDB-Abholwegs.
    ///
    /// `tmdbVendAttestKeyID` fehlt mit Absicht, siehe Typ-Doku.
    static let legacyDefaultsKeys = [
        "tmdbEnrichmentEnabled",
        "tmdbArtworkEnrichmentEnabled",
        "tmdbInformationEnrichmentEnabled",
        "tmdbCreditsEnrichmentEnabled",
        "tmdbCredentialGeneration",
        "tmdbVendFetchedAt",
        "tmdbVendExpiresIn"
    ]

    /// **Nachbedingung: Danach trägt `defaults` keinen der oben genannten Schlüssel mehr.**
    ///
    /// Ohne Merker und damit ohne neuen Zustand: Niemand schreibt die Schlüssel noch, ein zweiter
    /// Lauf findet also nichts vor und ist harmlos. Das ist billiger und ehrlicher als ein „wurde
    /// schon migriert"-Wert, der selbst gepflegt werden müsste.
    public static func removeLegacyDefaults(defaults: UserDefaults = .standard) {
        for key in legacyDefaultsKeys {
            defaults.removeObject(forKey: key)
        }
    }
}
