import Foundation
import Security

/// Service-weite Schlüsselbund-Löschung für den Reset (B-728).
///
/// Das vorhandene `KeychainCredentialStore.delete(credentialRef:)` löscht nur eine
/// Referenz und nur die Synchronizable-Variante, mit der der Store gebaut wurde.
/// Der Reset muss den ganzen Service leeren — lokal **und** iCloud-Keychain —
/// deshalb `kSecAttrSynchronizableAny` und kein `kSecAttrAccount`.
///
/// tvOS erreicht die iCloud-Kopie trotzdem nicht (B-517). Das ist keine Lücke
/// dieser Query, sondern eine Apple-Grenze.
public enum KeychainServiceWideDeletionError: Error, Equatable {
    case failed(OSStatus)
}

public enum KeychainServiceWideDeletion {
    public static let productionService = "de.lokalwerk.iptv.credentials"

    public static func query(service: String = productionService) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
    }

    /// Leert den Service. Ein leerer Service (`errSecItemNotFound`) ist Erfolg —
    /// der Schritt ist idempotent.
    public static func deleteAll(service: String = productionService) throws {
        let status = SecItemDelete(query(service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceWideDeletionError.failed(status)
        }
    }

    /// Ob noch mindestens ein Item unter dem Service liegt. Die Nachbedingung
    /// braucht nur leer gegen nicht-leer, keine vollständige Liste.
    public static func remainingCountQuery(service: String = productionService) -> [String: Any] {
        var query = query(service: service)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        return query
    }

    public static func remainingCount(service: String = productionService) throws -> Int {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(remainingCountQuery(service: service) as CFDictionary, &item)
        if status == errSecItemNotFound { return 0 }
        guard status == errSecSuccess else {
            throw KeychainServiceWideDeletionError.failed(status)
        }
        return 1
    }
}
