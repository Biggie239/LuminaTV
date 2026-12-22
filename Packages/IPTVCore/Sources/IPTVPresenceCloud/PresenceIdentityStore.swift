import Foundation
import IPTVModels
import IPTVPresence
import IPTVSync
import Security

/// Die drei Konten (Accounts) der Präsenz im Schlüsselbund. Eine Pflegestelle: Die App nimmt sie
/// in `preservedAccounts` des ferngesteuerten Aufräum-Resets auf (sonst löschte `deleteOrphanedKeychain`
/// Kennung und Schlüssel des Geräts), und der Rohwert ist ein Vertrag mit installierten Geräten.
public enum PresenceIdentityAccount {
    public static let deviceID = "presence.deviceID"
    public static let key = "presence.key"
    public static let revision = "presence.revision"

    public static let all: Set<String> = [deviceID, key, revision]
}

public enum PresenceIdentityError: Error, Equatable, Sendable {
    case keychain(OSStatus)
    /// Ein Eintrag liegt vor, ist aber nicht lesbar. Er wird nie überschrieben, ohne dass der
    /// Aufrufer es bewusst tut (sonst erzeugte ein Lesefehler still eine neue Gerätekennung).
    case malformed
}

/// Gerätelokale Ablage von Kennung, gemeinsamem Schlüssel und zuletzt vergebener Revision.
///
/// **Lesen unterscheidet „nichts da“ (`nil`) von „nicht lesbar“ (wirft).** Bei gesperrtem
/// Schlüsselbund liefert die Abfrage Fehler, nicht „leer“; wer das als „leer“ läse, legte eine neue
/// Kennung an und verwaiste den alten Record.
public protocol PresenceIdentityStoring: Sendable {
    func loadDeviceID() throws -> PresenceDeviceID?
    func saveDeviceID(_ id: PresenceDeviceID) throws
    func loadKey() throws -> Data?
    func saveKey(_ key: Data) throws
    func loadRevision() throws -> UInt64?
    func saveRevision(_ revision: UInt64) throws
}

/// Schlüsselbund-Ablage im Service der Zugangsdaten (`KeychainServiceWideDeletion.productionService`).
///
/// - **Nicht synchronisierbar** (`kSecAttrSynchronizable: false`): Die Kennung IST die Installation;
///   ein zweites Gerät mit derselben Kennung wäre ein Selbstwiderspruch. Der Schlüssel kommt über
///   die Zone, nicht über die iCloud-Keychain (tvOS kann sie ohnehin nicht, B-517).
/// - **Zugriffsstufe `KeychainAccessibilityMigration.deviceOnlyTarget`** (B-950): Die Kennung darf
///   auch über ein verschlüsseltes Backup nicht auf ein anderes Gerät wandern — ein aus dem Backup
///   eingerichtetes iPhone trüge sonst die Kennung des alten. Jedes Schreiben setzt die Stufe; die
///   Wanderung beim Start prüft gegen dieselbe Regel.
/// - Damit greifen alle drei Löschwege des Resets (voll, lokal, gescopt) ohne eigenen Code.
/// - Jedes Schreiben prüft die Reset-Sperre **ohne `await`** davor.
public struct KeychainPresenceIdentityStore: PresenceIdentityStoring {
    public let service: String

    public init(service: String = KeychainServiceWideDeletion.productionService) {
        self.service = service
    }

    /// Gerätelokal (`kSecAttrSynchronizable: false`) → die gerätelokale Stufe aus derselben Regel wie
    /// die Wanderung (B-950).
    static let accessibility = KeychainAccessibilityMigration.target(synchronizable: false)

    func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func read(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PresenceIdentityError.keychain(status) }
        guard let data = item as? Data else { throw PresenceIdentityError.malformed }
        return data
    }

    private func write(_ data: Data, account: String) throws {
        // Die Sperre unmittelbar vor dem Schreiben, kein `await` dazwischen.
        try ResetGate.allowOrThrow()
        let updateStatus = SecItemUpdate(
            baseQuery(account: account) as CFDictionary,
            [
                kSecValueData as String: data,
                kSecAttrAccessible as String: Self.accessibility
            ] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw PresenceIdentityError.keychain(updateStatus) }
        var add = baseQuery(account: account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = Self.accessibility
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw PresenceIdentityError.keychain(addStatus) }
    }

    public func loadDeviceID() throws -> PresenceDeviceID? {
        guard let data = try read(account: PresenceIdentityAccount.deviceID) else { return nil }
        guard let text = String(data: data, encoding: .utf8), let uuid = UUID(uuidString: text) else {
            throw PresenceIdentityError.malformed
        }
        return PresenceDeviceID(uuid)
    }

    public func saveDeviceID(_ id: PresenceDeviceID) throws {
        try write(Data(id.description.utf8), account: PresenceIdentityAccount.deviceID)
    }

    public func loadKey() throws -> Data? {
        try read(account: PresenceIdentityAccount.key)
    }

    public func saveKey(_ key: Data) throws {
        try write(key, account: PresenceIdentityAccount.key)
    }

    public func loadRevision() throws -> UInt64? {
        guard let data = try read(account: PresenceIdentityAccount.revision) else { return nil }
        guard let text = String(data: data, encoding: .utf8), let value = UInt64(text) else {
            throw PresenceIdentityError.malformed
        }
        return value
    }

    public func saveRevision(_ revision: UInt64) throws {
        try write(Data(String(revision).utf8), account: PresenceIdentityAccount.revision)
    }
}
