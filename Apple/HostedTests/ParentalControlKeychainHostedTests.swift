import Foundation
import Security
import Testing
import IPTVModels
@testable import IPTVSync

/// **B-876 PR 2: Der Jugendschutz-Speicher gegen den echten Schlüsselbund.**
///
/// Gehostet, weil ein Paket-Testbündel ohne App keine Schlüsselbund-Berechtigung hat (-34018,
/// siehe `KeychainCredentialStoreHostedTests`). Jeder Test arbeitet in einem **eigenen Test-Dienst**
/// und räumt ihn danach ab; der Produktionsdienst `de.lokalwerk.iptv.parentalcontrol` wird nie
/// angefasst.
@Suite(.serialized) struct ParentalControlKeychainHostedTests {

    // MARK: - Hilfen

    static func makeService() -> String {
        "de.lokalwerk.iptv.parentalcontrol.test.\(UUID().uuidString)"
    }

    static func cleanUp(_ service: String) {
        try? KeychainServiceWideDeletion.deleteAll(service: service)
    }

    func record() throws -> PINRecord {
        try PINHasher.makeRecord(for: #require(ParentalPIN("4711")), iterations: 1_000)
    }

    /// Legt ein Item **am Store vorbei** an — für beschädigte und fremde Inhalte.
    func addRaw(service: String, account: String, data: Data) {
        Self.addRawItem(service: service, account: account, data: data)
    }

    static func addRawItem(service: String, account: String, data: Data) {
        var query = KeychainParentalControlStore.query(service: service, account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #expect(SecItemAdd(query as CFDictionary, nil) == errSecSuccess)
    }

    func rawData(service: String, account: String) -> Data? {
        var query = KeychainParentalControlStore.query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    func attributes(service: String, account: String) -> [String: Any]? {
        var query = KeychainParentalControlStore.query(service: service, account: account)
        // Für die Prüfung bewusst weit: auch synchronisierbare Kopien würden sichtbar.
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnAttributes as String] = true
        query[kSecReturnPersistentRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? [String: Any]
    }

    // MARK: - Speichern und Lesen

    @Test func addsAndReadsBackAllThreeStores() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let store = KeychainParentalControlStore(service: service)

        #expect(store.loadPINRecord() == .notFound)
        #expect(store.loadAttemptState() == .notFound)
        #expect(store.loadLockList() == .notFound)

        let pin = try record()
        try store.savePINRecord(pin)
        let attempts = PINAttemptState(failedAttempts: 6, lastFailure: Date(timeIntervalSince1970: 1_700_000_000))
        try store.saveAttemptState(attempts)
        let list = try #require(ContentLockList(locksSettings: false))
        try store.saveLockList(list)

        #expect(store.loadPINRecord() == .found(pin))
        #expect(store.loadAttemptState() == .found(attempts))
        #expect(store.loadLockList() == .found(list))

        try store.clearAttemptState()
        #expect(store.loadAttemptState() == .notFound)
        // Ein zweites Löschen eines fehlenden Eintrags ist Erfolg.
        try store.clearAttemptState()
    }

    @Test func updatesInPlaceSoTheItemNeverDisappears() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let store = KeychainParentalControlStore(service: service)

        try store.saveAttemptState(PINAttemptState(failedAttempts: 1, lastFailure: nil))
        let before = try #require(attributes(service: service, account: KeychainParentalControlStore.attemptsAccount))
        let refBefore = try #require(before[kSecValuePersistentRef as String] as? Data)

        try store.saveAttemptState(PINAttemptState(failedAttempts: 2, lastFailure: nil))
        let after = try #require(attributes(service: service, account: KeychainParentalControlStore.attemptsAccount))
        let refAfter = try #require(after[kSecValuePersistentRef as String] as? Data)

        // Gleiche Zeile: Ein Löschen mit Neuanlage ergäbe eine neue persistente Referenz.
        #expect(refBefore == refAfter)
        #expect(store.loadAttemptState() == .found(PINAttemptState(failedAttempts: 2, lastFailure: nil)))
    }

    // MARK: - Gefunden, nicht gefunden, nicht lesbar

    @Test func corruptDataIsUnreadableNeverNotFound() {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let garbage = Data("kein json".utf8)
        addRaw(service: service, account: KeychainParentalControlStore.pinAccount, data: garbage)
        addRaw(service: service, account: KeychainParentalControlStore.attemptsAccount, data: garbage)
        addRaw(service: service, account: KeychainParentalControlStore.lockListAccount, data: garbage)
        let store = KeychainParentalControlStore(service: service)

        #expect(store.loadPINRecord() == .unreadable)
        #expect(store.loadAttemptState() == .unreadable)
        #expect(store.loadLockList() == .unreadable)
    }

    // MARK: - Gerätelokal

    @Test func itemsAreNeverSynchronizableAndOnlyAfterFirstUnlockThisDevice() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let store = KeychainParentalControlStore(service: service)
        try store.savePINRecord(record())

        let attrs = try #require(attributes(service: service, account: KeychainParentalControlStore.pinAccount))
        // `kSecAttrSynchronizable` kommt als 0 oder als fehlender Schlüssel zurück, nie als 1.
        let sync = attrs[kSecAttrSynchronizable as String]
        #expect((sync as? Bool) != true && (sync as? Int) != 1)
        #expect(attrs[kSecAttrAccessible as String] as? String
            == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    @Test func everyQueryPinsSynchronizableToFalseAndNeverNamesTheAccessibility() {
        let query = KeychainParentalControlStore.query(service: "s", account: "a")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecAttrAccessible as String] == nil)
        #expect(query[kSecAttrService as String] as? String == "s")
    }

    // MARK: - Unbekannte Fassung

    @Test func anUnknownVersionLockListIsReportedAndNeverOverwritten() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let foreign = Data(#"{"version":99,"zukunft":true}"#.utf8)
        addRaw(service: service, account: KeychainParentalControlStore.lockListAccount, data: foreign)
        let store = KeychainParentalControlStore(service: service)

        #expect(store.loadLockList() == .unknownVersion(99))
        let list = try #require(ContentLockList())
        #expect(throws: ParentalControlStoreError.refusedToOverwrite) { try store.saveLockList(list) }
        #expect(rawData(service: service, account: KeychainParentalControlStore.lockListAccount) == foreign)
    }

    @Test func aCorruptLockListMayBeRebuilt() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        addRaw(service: service, account: KeychainParentalControlStore.lockListAccount, data: Data("{".utf8))
        let store = KeychainParentalControlStore(service: service)
        let list = try #require(ContentLockList(locksRecognizedAdult: false))

        try store.saveLockList(list)
        #expect(store.loadLockList() == .found(list))
    }

    // MARK: - Reset-Port

    @Test func theResetPortDeletesTheWholeService() throws {
        let service = Self.makeService()
        defer { Self.cleanUp(service) }
        let store = KeychainParentalControlStore(service: service)
        try store.savePINRecord(record())
        try store.saveAttemptState(PINAttemptState(failedAttempts: 2, lastFailure: .now))
        try store.saveLockList(#require(ContentLockList()))
        // Ein fremdes Item im selben Dienst fällt ebenfalls (ganzer Dienst).
        addRaw(service: service, account: "fremd", data: Data("x".utf8))

        try LiveParentalControlReset(service: service).deleteParentalControl()

        #expect(store.loadPINRecord() == .notFound)
        #expect(store.loadAttemptState() == .notFound)
        #expect(store.loadLockList() == .notFound)
        #expect(try KeychainServiceWideDeletion.remainingCount(service: service) == 0)
        // Idempotent auf leerem Dienst.
        try LiveParentalControlReset(service: service).deleteParentalControl()
    }

    @Test func theResetPortLeavesOtherServicesAlone() throws {
        let service = Self.makeService()
        let other = Self.makeService()
        defer { Self.cleanUp(service); Self.cleanUp(other) }
        let otherStore = KeychainParentalControlStore(service: other)
        let pin = try record()
        try otherStore.savePINRecord(pin)
        try KeychainParentalControlStore(service: service).savePINRecord(pin)

        try LiveParentalControlReset(service: service).deleteParentalControl()

        #expect(otherStore.loadPINRecord() == .found(pin))
    }

    // MARK: - Eigene Engine mit echtem Port

    private func makeEngine(service: String, scopeRoot: URL) throws -> AppResetEngine {
        let suiteName = "de.lokalwerk.iptv.parental-reset-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return AppResetEngine(
            stateStore: MemoryAppResetStateStore(),
            container: try ModelContainerFactory.makeInMemoryContainer(),
            files: DirectoryTreeReset.withoutProtectedFileMarker(roots: [scopeRoot]),
            keychain: LiveKeychainReset(service: "\(service).credentials"),
            userDefaults: PersistentDomainReset(defaults: defaults, domainName: suiteName),
            runLock: AppResetRunLock(),
            // Ferngesteuerte Läufe schreiben ihren Cursor vor dem Abschluss fest.
            cursorStore: MemoryResetSignalCursorStore(initial: nil),
            parentalControl: LiveParentalControlReset(service: service)
        )
    }

    @Test func aLocalResetWithTheRealPortDeletesPINAndList() async throws {
        let service = Self.makeService()
        let root = FileManager.default.temporaryDirectory.appending(path: "parental-reset-\(UUID().uuidString)")
        defer { Self.cleanUp(service); Self.cleanUp("\(service).credentials") }
        let store = KeychainParentalControlStore(service: service)
        try store.savePINRecord(record())
        try store.saveLockList(#require(ContentLockList()))
        let engine = try makeEngine(service: service, scopeRoot: root)

        try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            try await engine.run(scope: .ownLocal)
        }

        #expect(store.loadPINRecord() == .notFound)
        #expect(store.loadLockList() == .notFound)
    }

    @Test func aRemoteResetWithTheRealPortLeavesPINAndList() async throws {
        let service = Self.makeService()
        let root = FileManager.default.temporaryDirectory.appending(path: "parental-reset-\(UUID().uuidString)")
        defer { Self.cleanUp(service); Self.cleanUp("\(service).credentials") }
        let store = KeychainParentalControlStore(service: service)
        let pin = try record()
        let list = try #require(ContentLockList())
        try store.savePINRecord(pin)
        try store.saveLockList(list)

        for scope in [AppResetScope.remoteFull(number: 1), .remoteCleanup(number: 1)] {
            let engine = try makeEngine(service: service, scopeRoot: root)
            try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
                try await engine.run(scope: scope)
            }
            #expect(store.loadPINRecord() == .found(pin))
            #expect(store.loadLockList() == .found(list))
        }
    }
}
