import Foundation
import Security

/// Löscht beim B-803-Reset ausschließlich Zugangsdaten dieses Geräts.
///
/// Auf iOS bleiben synchronisierbare Items und damit ihre iCloud-Keychain-Kopie erhalten.
/// Apple TV synchronisiert diese Zugangsdaten nicht (B-517), daher ist dort der gesamte
/// Credentials-Service gerätelokal und darf vollständig geleert werden.
public enum KeychainLocalDeletion {
    public static func query(
        service: String = KeychainServiceWideDeletion.productionService
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        #if os(iOS)
        query[kSecAttrSynchronizable as String] = false
        #else
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        #endif
        return query
    }

    public static func deleteAll(
        service: String = KeychainServiceWideDeletion.productionService
    ) throws {
        let status = SecItemDelete(query(service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceWideDeletionError.failed(status)
        }
    }

    public static func remainingCount(
        service: String = KeychainServiceWideDeletion.productionService
    ) throws -> Int {
        var query = query(service: service)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return 0 }
        guard status == errSecSuccess else {
            throw KeychainServiceWideDeletionError.failed(status)
        }
        return 1
    }
}
