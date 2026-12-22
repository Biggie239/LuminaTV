import CryptoKit
import Foundation
import IPTVModels
import IPTVSync

/// Wo die TMDB-Anbindung von 2.0 ihren Schlüssel herbekommt (B-902, PR 3).
///
/// **Es gibt keinen Schlüssel des Nutzers (F3).** Der Schlüssel kommt ausschließlich vom
/// Ausliefer-Dienst (Route `/v1`, derselbe Schlüssel wie 1.1).
///
/// **Gerätelokal, auf jeder Plattform** (`synchronizable: false`). Jedes Gerät holt sich selbst
/// einen; ein synchronisierter brächte nur Rennen beim Erneuern, und auf tvOS gibt es ohnehin keine
/// Synchronisation (B-517). Nie in CloudKit oder SwiftData (Regel 4).
///
/// **Neue Namen für alles** (Plan 6.2, Risiko R4): Der Schlüsselbund-Platz ist ein anderer als der
/// des 1.1-Schlüssels (`legacyVendedKeyRef`), und kein Merker trägt einen Namen aus
/// `LegacyTMDBKeychain.legacyDefaultsKeys` — ein 1.4-Build auf demselben Gerät löschte sie sonst
/// bei jedem Start.
///
/// **Generation (B-709):** Speichern und Verwerfen zählen `keyGenerationKey` hoch,
/// aber nur bei einem echten Wechsel. Flächen hängen ihren Ladelauf daran (ab PR 4a).
///
/// **Kein Logger in diesem Typ** — der Schlüssel darf niemals geloggt werden (ADR 0002).
public enum TMDBKeyConfiguration {
    /// Zählt echte Wechsel des abgelegten Schlüssels. Kein Geheimnis. Gerätelokal und beim
    /// quellenbezogenen Zurücksetzen erhalten (`SourceScopedDefaultsReset.preservedKeys`).
    public static let keyGenerationKey = "tmdbKeyGeneration"

    /// Zählt echte Wechsel des **Haltegrunds** des Abholwegs (gesperrt, nicht ausgewiesen, nicht
    /// unterstützt), damit eine offene Einstellungsseite ihren Hinweis neu liest.
    public static let noticeGenerationKey = "tmdbKeyNoticeGeneration"

    /// Gerätelokaler Schlüsselbund-Platz des Schlüssels für 2.0. Bewusst **nicht** der Platz des
    /// 1.1-Schlüssels.
    public static var vendedKeyRef: UUID {
        guard let ref = UUID(uuidString: "5E0B7C3A-91D4-4F6B-B2A8-3C7E19D0F4A6") else {
            preconditionFailure("TMDBKeyConfiguration.vendedKeyRef ist keine gültige UUID-Konstante.")
        }
        return ref
    }

    /// Der Platz, unter dem Version 1.1 ihren zentral ausgelieferten Schlüssel ablegte
    /// (`TMDBConfiguration.vendedCredentialRef`, `11cb50c8~1`). Gerätelokal; 2.0 liest ihn nie und
    /// löscht ihn einmal beim Start (`removeLegacyVendedKey`). **Nicht** der Nutzerschlüssel aus
    /// 1.1 (`LegacyTMDBKeychain.credentialRef`) — der bleibt unberührt.
    static var legacyVendedKeyRef: UUID {
        guard let ref = UUID(uuidString: "C4B2D9E7-3F81-4A26-8D5C-7E0A1B4F62D3") else {
            preconditionFailure("TMDBKeyConfiguration.legacyVendedKeyRef ist keine gültige UUID-Konstante.")
        }
        return ref
    }

    /// **Nie synchronisiert.**
    public static var vendedKeyStore: any CredentialStoring {
        KeychainCredentialStore(synchronizable: false)
    }

    /// Der abgelegte Schlüssel (UTF-8). `nil`, wenn keiner da ist.
    public static func vendedKey(store: any CredentialStoring) -> String? {
        guard let data = try? store.load(credentialRef: vendedKeyRef) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// **Womit rufe ich TMDB auf — und welcher Abdruck gehört dazu?** `nil` ohne brauchbaren Schlüssel.
    public static func resolvedKey(store: any CredentialStoring = vendedKeyStore) -> ResolvedTMDBKey? {
        guard let key = vendedKey(store: store), !key.isEmpty else { return nil }
        return ResolvedTMDBKey(apiKey: key, fingerprint: fingerprint(of: key))
    }

    /// Abdruck eines Schlüssels — nie der Schlüssel selbst (SHA-256, erste acht Bytes, hexadezimal).
    public static func fingerprint(of key: String) -> String {
        SHA256.hash(data: Data(key.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Legt den ausgelieferten Schlüssel ab. Leeres wird nicht gespeichert; die Generation steigt
    /// nur bei einem echten Wechsel.
    public static func saveVendedKey(
        _ key: String, store: any CredentialStoring, defaults: UserDefaults = .standard
    ) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        guard vendedKey(store: store) != trimmed else { return }
        try store.save(credentialRef: vendedKeyRef, secret: data)
        bump(keyGenerationKey, defaults: defaults)
    }

    /// Verwirft den Schlüssel — etwa, wenn TMDB ihn zurückweist. Die Generation steigt nur, wenn
    /// wirklich etwas entfernt wurde.
    public static func removeVendedKey(store: any CredentialStoring, defaults: UserDefaults = .standard) {
        guard vendedKey(store: store) != nil else { return }
        store.delete(credentialRef: vendedKeyRef)
        bump(keyGenerationKey, defaults: defaults)
    }

    /// **Nachbedingung: Der 1.1-Platz ist leer.** Ohne Merker; ein zweiter Lauf findet nichts vor.
    public static func removeLegacyVendedKey(store: any CredentialStoring = vendedKeyStore) {
        store.delete(credentialRef: legacyVendedKeyRef)
    }

    public static func keyGeneration(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: keyGenerationKey)
    }

    public static func noticeGeneration(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: noticeGenerationKey)
    }

    /// Meldet einen echten Wechsel des Haltegrunds (`MetadataKeyVendor`).
    public static func bumpNoticeGeneration(defaults: UserDefaults = .standard) {
        bump(noticeGenerationKey, defaults: defaults)
    }

    private static func bump(_ key: String, defaults: UserDefaults) {
        ResetGate.writeUnlessResetting(defaults.integer(forKey: key) + 1, forKey: key, defaults: defaults)
    }
}
