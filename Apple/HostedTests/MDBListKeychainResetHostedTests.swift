import Foundation
import Security
import Testing
import IPTVMetadata
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-909 (PR 2): Der MDBList-Schlüssel überlebt das quellenbezogene Aufräumen und fällt bei den vollen
/// Wegen — jeder Weg getrennt, am echten Schlüsselbund unter einem eigenen Test-Service (nie dem
/// Produktions-Service) und mit dem Port, den die App tatsächlich baut (`makeKeychainReset`).
@Suite(.serialized) @MainActor struct MDBListKeychainResetHostedTests {
    private func testService() -> String {
        "de.lokalwerk.iptv.tests.b909.\(UUID().uuidString)"
    }

    private func port(service: String) -> LiveKeychainReset {
        var port = AppResetController.makeKeychainReset()
        port.service = service
        return port
    }

    private func cleanUp(service: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ] as CFDictionary)
    }

    @discardableResult
    private func add(service: String, account: String, synchronizable: Bool) -> OSStatus {
        SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data("x".utf8),
            kSecAttrSynchronizable as String: synchronizable,
            kSecAttrAccessible as String: synchronizable
                ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ] as CFDictionary, nil)
    }

    private var keyAccount: String { MDBListKeyConfiguration.keyRef.uuidString }

    @Test func theCleanupPortExemptsTheMDBListKey() {
        #expect(AppResetController.makeKeychainReset().preservedAccounts.contains(keyAccount))
    }

    /// Quellenbezogenes Aufräumen: der Schlüssel bleibt, ein fremdes Konto fällt.
    @Test func sourceScopedCleanupKeepsTheKey() throws {
        let service = testService()
        defer { cleanUp(service: service) }
        #expect(add(service: service, account: keyAccount, synchronizable: false) == errSecSuccess)
        #expect(add(service: service, account: UUID().uuidString, synchronizable: false) == errSecSuccess)

        let port = port(service: service)
        try port.deleteOrphanedCredentials()

        #expect(try KeychainScopedDeletion.accounts(service: service) == [keyAccount])
        #expect(try port.remainingOrphanedCount() == 0)
    }

    /// Voller Reset: der Schlüssel fällt mit.
    @Test func fullResetDeletesTheKey() throws {
        let service = testService()
        defer { cleanUp(service: service) }
        #expect(add(service: service, account: keyAccount, synchronizable: false) == errSecSuccess)

        let port = port(service: service)
        try port.deleteAllCredentials()

        #expect(try port.remainingCount() == 0)
        #expect(try KeychainScopedDeletion.accounts(service: service).isEmpty)
    }

    /// „Lokal löschen“ (nur dieses Gerät): Auf iPhone/iPad bleibt der synchronisierte Schlüssel samt
    /// iCloud-Kopie bestehen (bestehende Regel von `KeychainLocalDeletion`); ein gerätelokaler fiele.
    @Test func localResetFollowsTheExistingRule() throws {
        let service = testService()
        defer { cleanUp(service: service) }
        let status = add(service: service, account: keyAccount, synchronizable: true)
        #expect(status == errSecSuccess)

        try port(service: service).deleteLocalCredentials()

        #if os(iOS)
        #expect(try KeychainScopedDeletion.accounts(service: service) == [keyAccount])
        #endif
    }

    @Test func localResetDeletesADeviceLocalKey() throws {
        let service = testService()
        defer { cleanUp(service: service) }
        #expect(add(service: service, account: keyAccount, synchronizable: false) == errSecSuccess)

        try port(service: service).deleteLocalCredentials()

        #expect(try KeychainScopedDeletion.accounts(service: service).isEmpty)
    }
}
