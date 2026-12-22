import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif

/// Stabile, gerätelokale, NICHT sicherungsfähige Installations-Kennung (B-728).
///
/// `FileAppResetStateStore` bindet den Reset-Marker an diese Kennung: Ein aus einem Backup
/// wiederhergestellter Marker einer ANDEREN Installation wird damit ignoriert statt ausgeführt
/// (Plan 3.2, `AppResetStateStore.swift` Doku).
///
/// **Eine Quelle, nicht zwei.** Die Kennung lebt ausschließlich im eigenen Keychain-Service.
/// `identifierForVendor` ist nur der einmalige Saatwert, wenn noch kein Item existiert —
/// niemals eine zweite, später wieder bevorzugte Quelle. Zwei Quellen würden denselben
/// laufenden Marker nach einem Neustart (Vendor-ID kurz `nil`) als fremd verwerfen.
///
/// **Bewusst NICHT die UserDefaults-Domain** — die löscht der letzte Reset-Schritt selbst.
/// **Bewusst NICHT der Zugangs-Schlüsselbund-Service** (`de.lokalwerk.iptv.credentials`) —
/// den räumt der Reset service-weit.
///
/// **Fail-closed:** Ist der Schlüsselbund nicht lesbar (Gerät nach Neustart noch gesperrt,
/// `AfterFirstUnlockThisDeviceOnly`), wird keine neue Kennung erfunden. Der Aufrufer hält an,
/// statt einen vorhandenen Marker still als „kein Reset" zu lesen.
///
/// **UIKit-Ausnahme (dokumentiert, wie `IdleTimerGuard`):** `identifierForVendor` ist der
/// einzige API-Weg zu einer stabilen Saat ohne eigenes Provisioning. Der Zugriff bleibt auf
/// diese eine Stelle beschränkt.
enum InstallIdentity {
    static let keychainService = "de.lokalwerk.iptv.install"
    private static let keychainAccount = "installID"

    enum IdentityError: Error, Equatable {
        case unavailable
    }

    enum Resolution: Equatable {
        case useExisting(String)
        case createNew(String)
        case unavailable
    }

    /// Liest oder erzeugt die gerätelokale Kennung. Wirft `.unavailable`, wenn der
    /// Schlüsselbund die Kennung gerade nicht hergibt — der Aufrufer darf dann keinen
    /// vorhandenen Marker als `.idle` lesen.
    @MainActor
    static func current() throws -> String {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        let existing: String?
        if status == errSecSuccess, let data = item as? Data {
            existing = String(data: data, encoding: .utf8)
        } else {
            existing = nil
        }
        #if canImport(UIKit)
        let vendorID = UIDevice.current.identifierForVendor?.uuidString
        #else
        let vendorID: String? = nil
        #endif
        switch resolve(
            keychainStatus: status,
            existingValue: existing,
            vendorID: vendorID,
            generatedFallback: UUID().uuidString
        ) {
        case .useExisting(let identity):
            return identity
        case .createNew(let seed):
            return try persistOrRead(seed)
        case .unavailable:
            throw IdentityError.unavailable
        }
    }

    /// Reine Ableitung: Keychain-Status + vorhandener Wert + optionale Vendor-Saat.
    /// Ohne Seiteneffekt, deshalb per Hosted-Test abgedeckt.
    static func resolve(
        keychainStatus: OSStatus,
        existingValue: String?,
        vendorID: String?,
        generatedFallback: String
    ) -> Resolution {
        switch keychainStatus {
        case errSecSuccess:
            if let existingValue, !existingValue.isEmpty {
                return .useExisting(existingValue)
            }
            return .unavailable
        case errSecItemNotFound:
            if let vendorID, !vendorID.isEmpty {
                return .createNew(vendorID)
            }
            return .createNew(generatedFallback)
        default:
            // `errSecInteractionNotAllowed` nach Neustart vor dem Entsperren, und jeder
            // andere Lesefehler: keine neue Kennung erfinden.
            return .unavailable
        }
    }

    /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` UND `kSecAttrSynchronizable = false`
    /// halten das Item strikt gerätelokal — es darf über iCloud-Keychain nicht wandern.
    private static func persistOrRead(_ seed: String) throws -> String {
        guard let data = seed.data(using: .utf8) else { throw IdentityError.unavailable }
        var addQuery = baseQuery()
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess { return seed }
        if status == errSecDuplicateItem, let existing = readExisting() {
            return existing
        }
        throw IdentityError.unavailable
    }

    private static func readExisting() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrSynchronizable as String: false
        ]
    }
}
