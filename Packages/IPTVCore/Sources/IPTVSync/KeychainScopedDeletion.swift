import Foundation
import Security

/// Schlüsselbund-Löschung mit Ausnahmen (B-743).
///
/// Der Aufräum-Weg eines ferngesteuerten Resets löscht die **verwaisten** Zugänge: Nach dem
/// Löschen der synchronisierten Zeilen gibt es keine Quelle mehr, also ist jede Quell-Referenz
/// verwaist. Der TMDB-Schlüssel ist quellenunabhängig und zählt zu den allgemeinen
/// Einstellungen, die diese Variante ausdrücklich erhält (Entscheid 4).
///
/// **Warum nicht service-weit löschen und den TMDB-Eintrag danach neu schreiben:** Der Wert
/// müsste dafür durch den Arbeitsspeicher wandern, und ein Absturz zwischen Löschen und
/// Zurückschreiben verlöre ihn ersatzlos. Nicht anfassen ist die einzige Variante, die auch bei
/// Abbruch stimmt.
///
/// **Bekannte Grenze, benannt statt repariert:** Hat das **auslösende** Gerät voll zurückgesetzt,
/// ist der synchronisierte TMDB-Eintrag über die iCloud-Keychain ohnehin kontenweit gefallen.
/// Das kann dieser Weg nicht verhindern — er entscheidet nur, was DIESES Gerät selbst löscht.
public enum KeychainScopedDeletion {
    /// Löscht alle Items des Service **außer** den genannten Accounts.
    ///
    /// Einzeln statt in einem Rutsch: `SecItemDelete` kennt kein „außer". Die Liste der Accounts
    /// wird deshalb zuerst gelesen, gefiltert und dann Item für Item gelöscht.
    ///
    /// `errSecItemNotFound` ist an beiden Stellen Erfolg — ein leerer Service und ein bereits
    /// gelöschtes Item bedeuten dasselbe: Der Schritt ist idempotent und übersteht eine
    /// Wiederaufnahme.
    public static func deleteAll(
        service: String = KeychainServiceWideDeletion.productionService,
        keepingAccounts: Set<String>
    ) throws {
        guard !keepingAccounts.isEmpty else {
            try KeychainServiceWideDeletion.deleteAll(service: service)
            return
        }

        for account in try accounts(service: service) where !keepingAccounts.contains(account) {
            var query = baseQuery(service: service)
            query[kSecAttrAccount as String] = account
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainServiceWideDeletionError.failed(status)
            }
        }
    }

    /// Wie viele Items außer den ausgenommenen noch stehen — die Nachbedingung des Schritts.
    public static func remainingCount(
        service: String = KeychainServiceWideDeletion.productionService,
        keepingAccounts: Set<String>
    ) throws -> Int {
        try accounts(service: service).filter { !keepingAccounts.contains($0) }.count
    }

    /// Alle Accounts des Service, lokal **und** aus der iCloud-Keychain
    /// (`kSecAttrSynchronizableAny`) — dieselbe Reichweite wie die service-weite Löschung.
    public static func accounts(
        service: String = KeychainServiceWideDeletion.productionService
    ) throws -> [String] {
        var query = baseQuery(service: service)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else {
            throw KeychainServiceWideDeletionError.failed(status)
        }
        guard let entries = item as? [[String: Any]] else { return [] }
        return entries.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    static func baseQuery(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
    }
}
