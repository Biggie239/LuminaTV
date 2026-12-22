import Foundation
import IPTVSync

/// Was von der TheTVDB-Anbindung der Versionen 1.2 bis 1.4 auf einem Gerät übrig bleiben kann
/// (B-902, PR 8) — **nur die Aufräumliste, kein Funktionscode.** Seit 2.0 spricht die App wieder
/// mit TMDB; kein Weg liest oder schreibt diese Werte noch.
///
/// Zwei Dinge liegen auf einem aktualisierten Gerät noch herum und werden bei jedem Start weggeräumt:
///
/// 1. **Die gerätelokalen Merker** in `UserDefaults` (`legacyDefaultsKeys`): der frühere Schalter
///    „Mit TheTVDB anreichern", die Token- und Hinweis-Generationen, der Versuchsstempel der
///    Beliebtheitsliste und Zeitstempel und Frischedauer des Token-Abholwegs.
/// 2. **Das zentral ausgelieferte Token** im gerätelokalen Schlüsselbund (`legacyTokenRef`). Es war
///    nie synchronisiert, andere Geräte sind also nicht betroffen.
///
/// **Ohne Merker, idempotent:** Niemand schreibt die Werte noch, ein zweiter Lauf findet nichts vor
/// und ist harmlos. **Kein Logging** — das Token darf nie geloggt werden (ADR 0002).
///
/// **Ausdrücklich nicht dabei:** alles, was 2.0 selbst anlegt (`tmdbKeyGeneration`,
/// `tmdbKeyNoticeGeneration`, `tmdbTrendingListAttempt`, `tmdbVendAttestKeyID` und die Plätze aus
/// `TMDBKeyConfiguration`). Ein neuer Name auf dieser Liste würde bei jedem Start gelöscht.
public enum LegacyTVDBCleanup {
    /// Die `UserDefaults`-Schlüssel der TheTVDB-Anbindung (feste Namen, wie 1.2 bis 1.4 sie schrieben).
    static let legacyDefaultsKeys = [
        "metadataTVDBEnrichmentEnabled",
        "tvdbTokenGeneration",
        "tvdbNoticeGeneration",
        "tvdbPopularListAttempt",
        "tvdbVendFetchedAt",
        "tvdbVendExpiresIn"
    ]

    /// Der gerätelokale Schlüsselbund-Platz des zentral ausgelieferten TheTVDB-Tokens. Bewusst kein
    /// `UUID(uuidString:)!`: Ein fehlgeschlagener Parse wäre ein Tippfehler an dieser Konstante, ein
    /// Programmierfehler und kein Laufzeitfall.
    static var legacyTokenRef: UUID {
        guard let ref = UUID(uuidString: "08F77375-8405-4F18-A0F6-2A355969983C") else {
            preconditionFailure("LegacyTVDBCleanup.legacyTokenRef ist keine gültige UUID-Konstante.")
        }
        return ref
    }

    /// **Nachbedingung: Danach trägt `defaults` keinen der Schlüssel aus `legacyDefaultsKeys` mehr.**
    public static func removeLegacyDefaults(defaults: UserDefaults = .standard) {
        for key in legacyDefaultsKeys {
            defaults.removeObject(forKey: key)
        }
    }

    /// Löscht das alte Token aus dem **gerätelokalen** Schlüsselbund; ohne Eintrag wirkungslos.
    public static func removeLegacyToken(
        store: any CredentialStoring = KeychainCredentialStore(synchronizable: false)
    ) {
        store.delete(credentialRef: legacyTokenRef)
    }
}
