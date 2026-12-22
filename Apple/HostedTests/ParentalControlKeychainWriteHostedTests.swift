import Foundation
import Security
import Testing
@testable import IPTVSync

/// B-876 PR 2: Nebenläufigkeit der Sperrliste und gerätelokale Dienst-Löschung,
/// gegen den echten Schlüsselbund mit eigenem Test-Dienst.
extension ParentalControlKeychainHostedTests {
    // MARK: - Prüfen und Schreiben der Sperrliste (Nebenläufigkeit)

    private static let foreignBlob = Data(#"{"version":99,"zukunft":true}"#.utf8)

    @Test func aForeignWriterBetweenCheckAndReplaceIsNotOverwritten() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let account = KeychainParentalControlStore.lockListAccount
        let foreign = Self.foreignBlob
        // Ausgangslage: gültige Liste. Zwischen Prüfung und Ersetzen tauscht ein „zweiter
        // Schreiber" sie gegen eine unbekannte Fassung aus.
        try KeychainParentalControlStore(service: service).saveLockList(#require(ContentLockList()))
        let store = KeychainParentalControlStore(
            service: service,
            hooks: .init(afterVersionCheck: {
                let query = KeychainParentalControlStore.query(service: service, account: account)
                SecItemUpdate(query as CFDictionary, [kSecValueData as String: foreign] as CFDictionary)
            })
        )

        #expect(throws: ParentalControlStoreError.refusedToOverwrite) {
            try store.saveLockList(#require(ContentLockList(locksSettings: false)))
        }
        #expect(rawData(service: service, account: account) == foreign)
    }

    @Test func aForeignAddBetweenNotFoundAndAddIsNotOverwritten() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let account = KeychainParentalControlStore.lockListAccount
        let foreign = Self.foreignBlob
        // Ausgangslage: keine Liste. Zwischen „nicht gefunden" und Anlegen legt ein zweiter
        // Schreiber eine unbekannte Fassung an → `errSecDuplicateItem` → erneute Prüfung.
        let store = KeychainParentalControlStore(
            service: service,
            hooks: .init(beforeAdd: {
                Self.addRawItem(service: service, account: account, data: foreign)
            })
        )

        #expect(throws: ParentalControlStoreError.refusedToOverwrite) {
            try store.saveLockList(#require(ContentLockList()))
        }
        #expect(rawData(service: service, account: account) == foreign)
    }

    @Test func aForeignAddOfAValidListIsReplacedAfterTheRecheck() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let account = KeychainParentalControlStore.lockListAccount
        let older = try #require(ContentLockList(locksRecognizedAdult: false)).encoded()
        let store = KeychainParentalControlStore(
            service: service,
            hooks: .init(beforeAdd: { Self.addRawItem(service: service, account: account, data: older) })
        )
        let list = try #require(ContentLockList(locksSettings: false))

        try store.saveLockList(list)
        #expect(store.loadLockList() == .found(list))
    }

    // MARK: - Dienstweite Löschung ist gerätelokal

    @Test func theServiceWideQueryIsDeviceLocalWithoutAccountOrAccessibility() {
        let query = KeychainParentalControlStore.serviceQuery(service: "s")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecAttrAccount as String] == nil)
        #expect(query[kSecAttrAccessible as String] == nil)
        #expect(query[kSecAttrService as String] as? String == "s")
    }

    @Test func theResetPortLeavesASynchronizableItemInTheServiceAlone() throws {
        let service = Self.makeService()
        defer {
            Self.cleanUp(service)
            let any: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
            ]
            SecItemDelete(any as CFDictionary)
        }
        var sync = KeychainParentalControlStore.query(service: service, account: "sync")
        sync[kSecAttrSynchronizable as String] = true
        sync[kSecValueData as String] = Data("x".utf8)
        let added = SecItemAdd(sync as CFDictionary, nil)
        // Kann der Simulator keine synchronisierbaren Items halten, trägt allein der
        // Abfragevertrag-Test oben; hier wird das nicht stillschweigend als bestanden gezählt.
        try #require(added == errSecSuccess, "Simulator speichert keine synchronisierbaren Items (OSStatus \(added))")
        try KeychainParentalControlStore(service: service).savePINRecord(record())

        try LiveParentalControlReset(service: service).deleteParentalControl()

        var probe = sync
        probe.removeValue(forKey: kSecValueData as String)
        probe[kSecAttrSynchronizable as String] = true
        probe[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        #expect(SecItemCopyMatching(probe as CFDictionary, &item) == errSecSuccess)
        #expect(KeychainParentalControlStore(service: service).loadPINRecord() == .notFound)
    }
}
