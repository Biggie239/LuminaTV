import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Ein Speicher, der wie der Schlüsselbund „nicht gefunden“ meldet und sich gezielt stören lässt.
private final class MDBListFakeKeychain: CredentialStoring, @unchecked Sendable {
    enum Failure: Error { case locked }

    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]
    var failReads = false
    var ignoreDeletes = false
    var failSaves = false

    func save(credentialRef: UUID, secret: Data) throws {
        try lock.withLock {
            if failSaves { throw KeychainCredentialStoreError.saveFailed(-1) }
            storage[credentialRef] = secret
        }
    }

    func load(credentialRef: UUID) throws -> Data {
        try lock.withLock {
            if failReads { throw KeychainCredentialStoreError.unavailable(-25308) }
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
    }

    func delete(credentialRef: UUID) {
        lock.withLock { if !ignoreDeletes { storage.removeValue(forKey: credentialRef) } }
    }

    func put(_ text: String, ref: UUID) { lock.withLock { storage[ref] = Data(text.utf8) } }
    func has(_ ref: UUID) -> Bool { lock.withLock { storage[ref] != nil } }
}

/// Ein Speicher, dessen Lesen immer mit dem gegebenen Fehler scheitert.
private struct MDBListFailingKeychain: CredentialStoring {
    let failure: any Error
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data { throw failure }
    func delete(credentialRef: UUID) {}
}

/// Die Ablage des MDBList-Schlüssels (B-909): Eingabeprüfung, drei Lesezustände, Generation, Entfernen.
@Suite struct MDBListKeyConfigurationTests {
    private func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let name = "MDBListKeyConfigurationTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    // MARK: - Eingabeprüfung

    @Test(arguments: [
        ("abcdefghij0123456789abcde", "abcdefghij0123456789abcde"),
        ("  abc123  ", "abc123"),
        ("\nabc123\t\n", "abc123"),
        ("A-b_c.d~e", "A-b_c.d~e"),
        ("!~", "!~"),
        (String(repeating: "a", count: 128), String(repeating: "a", count: 128)),
    ])
    func validInputIsNormalized(_ input: String, _ expected: String) {
        #expect(MDBListKeyConfiguration.normalizedKey(input) == expected)
    }

    @Test(arguments: [
        "", "   ", "\n\t ",
        "ab cd",           // Leerzeichen mitten im Schlüssel
        "ab\ncd",          // Zeilenumbruch mitten im Schlüssel
        "schlüssel",       // Umlaut
        "abc\u{7F}",       // DEL
        "abc\u{0}",        // NUL
        "abc🔑",           // Emoji
        "ａｂｃ",          // Vollbreiten-Zeichen
        String(repeating: "a", count: 129),
    ])
    func invalidInputIsRejected(_ input: String) {
        #expect(MDBListKeyConfiguration.normalizedKey(input) == nil)
    }

    // MARK: - Platz

    @Test func theSlotIsFixedAndDistinct() {
        #expect(MDBListKeyConfiguration.keyRef.uuidString == "344E8BAD-9D3F-41F2-8DC3-60D64F9A1D1D")
        #expect(MDBListKeyConfiguration.keyRef != TMDBKeyConfiguration.vendedKeyRef)
        #expect(MDBListKeyConfiguration.keyRef != TMDBKeyConfiguration.legacyVendedKeyRef)
        #expect(MDBListKeyConfiguration.keyRef != LegacyTMDBKeychain.credentialRef)
    }

    @Test func theGenerationNameIsFixedAndNotOnAnyLegacyList() {
        #expect(MDBListKeyConfiguration.keyGenerationKey == "mdblistKeyGeneration")
        #expect(!LegacyTMDBKeychain.legacyDefaultsKeys.contains(MDBListKeyConfiguration.keyGenerationKey))
        #expect(MDBListKeyConfiguration.keyGenerationKey != TMDBKeyConfiguration.keyGenerationKey)
        #expect(MDBListKeyConfiguration.keyGenerationKey != TMDBKeyConfiguration.noticeGenerationKey)
    }

    // MARK: - Speichern, Lesen

    @Test func aSavedKeyIsReadBackWithItsFingerprint() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()

        try MDBListKeyConfiguration.save("  mein0schluessel1 \n", store: store, defaults: isolated.defaults)

        guard case .present(let stored) = MDBListKeyConfiguration.read(store: store) else {
            Issue.record("Schlüssel nicht gelesen")
            return
        }
        #expect(stored.apiKey == "mein0schluessel1")
        #expect(stored.fingerprint == TMDBKeyConfiguration.fingerprint(of: "mein0schluessel1"))
        #expect(stored.fingerprint.count == 16)
        #expect(!stored.fingerprint.contains("mein"))
    }

    @Test func anInvalidKeyIsNeverStored() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()

        for bad in ["", "  ", "ab cd", "schlüssel", String(repeating: "x", count: 129)] {
            #expect(throws: MDBListKeyConfiguration.SaveError.invalidKey) {
                try MDBListKeyConfiguration.save(bad, store: store, defaults: isolated.defaults)
            }
        }
        #expect(MDBListKeyConfiguration.read(store: store) == .absent)
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 0)
    }

    @Test func aFailedSaveDoesNotCount() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        store.failSaves = true

        #expect(throws: KeychainCredentialStoreError.self) {
            try MDBListKeyConfiguration.save("abc123", store: store, defaults: isolated.defaults)
        }
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 0)
    }

    @Test func theGenerationCountsOnlyRealChanges() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        let defaults = isolated.defaults
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: defaults) == 0)

        try MDBListKeyConfiguration.save("key-one", store: store, defaults: defaults)
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: defaults) == 1, "neu abgelegt")

        try MDBListKeyConfiguration.save(" key-one ", store: store, defaults: defaults)
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: defaults) == 1, "derselbe Schlüssel: kein Wechsel")

        try MDBListKeyConfiguration.save("key-two", store: store, defaults: defaults)
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: defaults) == 2, "anderer Schlüssel: Wechsel")

        #expect(MDBListKeyConfiguration.remove(store: store, defaults: defaults))
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: defaults) == 3, "entfernt: Wechsel")

        #expect(MDBListKeyConfiguration.remove(store: store, defaults: defaults))
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: defaults) == 3, "nichts mehr da: kein Wechsel")
    }

    @Test func theGenerationDoesNotCountDuringAReset() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        let gate = ActivityQuiesce()
        gate.engage()
        // `KeychainCredentialStore.save` sperrt selbst; der Fake nicht — hier zählt nur der Zähler.
        ActivityQuiesce.$current.withValue(gate) {
            try? MDBListKeyConfiguration.save("key-one", store: store, defaults: isolated.defaults)
        }
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 0)
    }

    // MARK: - Drei Zustände

    @Test func readingHasThreeStates() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()

        #expect(MDBListKeyConfiguration.read(store: store) == .absent, "Schlüsselbund hat geantwortet: nichts da")

        try MDBListKeyConfiguration.save("key-one", store: store, defaults: isolated.defaults)
        if case .present = MDBListKeyConfiguration.read(store: store) {} else { Issue.record("erwartet: present") }

        store.failReads = true
        #expect(MDBListKeyConfiguration.read(store: store) == .unavailable, "gesperrt ist nicht entfernt")
    }

    @Test(arguments: [
        KeychainCredentialStoreError.unavailable(-25308),
        .readFailed(-25293),
        .decodeFailed,
        .saveFailed(-1),
    ])
    func anyReadErrorExceptNotFoundIsUnavailable(_ failure: KeychainCredentialStoreError) {
        #expect(MDBListKeyConfiguration.read(store: MDBListFailingKeychain(failure: failure)) == .unavailable)
    }

    @Test func aForeignErrorIsAlsoUnavailable() {
        #expect(MDBListKeyConfiguration.read(store: MDBListFailingKeychain(failure: MDBListFakeKeychain.Failure.locked)) == .unavailable)
    }

    @Test func unusableStoredBytesCountAsAbsent() {
        let store = MDBListFakeKeychain()
        store.put("", ref: MDBListKeyConfiguration.keyRef)
        #expect(MDBListKeyConfiguration.read(store: store) == .absent)
    }

    // MARK: - Entfernen

    @Test func removeConfirmsByReadingAgain() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        try MDBListKeyConfiguration.save("key-one", store: store, defaults: isolated.defaults)

        #expect(MDBListKeyConfiguration.remove(store: store, defaults: isolated.defaults))
        #expect(!store.has(MDBListKeyConfiguration.keyRef))
        #expect(MDBListKeyConfiguration.read(store: store) == .absent)
    }

    @Test func removeReportsFailureWhenTheKeyStaysAndDoesNotCount() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        try MDBListKeyConfiguration.save("key-one", store: store, defaults: isolated.defaults)
        store.ignoreDeletes = true

        #expect(!MDBListKeyConfiguration.remove(store: store, defaults: isolated.defaults))
        #expect(store.has(MDBListKeyConfiguration.keyRef))
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 1, "kein Wechsel gezählt")
    }

    @Test func removeReportsFailureWhenTheKeychainCannotBeRead() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        try MDBListKeyConfiguration.save("key-one", store: store, defaults: isolated.defaults)
        store.failReads = true

        #expect(!MDBListKeyConfiguration.remove(store: store, defaults: isolated.defaults), "unlesbar ist kein bestätigtes Entfernen")
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 1)
    }

    @Test func removeWithNothingStoredSucceedsWithoutCounting() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        #expect(MDBListKeyConfiguration.remove(store: MDBListFakeKeychain(), defaults: isolated.defaults))
        #expect(MDBListKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 0)
    }

    // MARK: - Kein Schlüssel in Beschreibungen

    @Test func noKeyInDescriptionsOfAStoredKey() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = MDBListFakeKeychain()
        try MDBListKeyConfiguration.save(mdblistTestKey, store: store, defaults: isolated.defaults)

        let reading = MDBListKeyConfiguration.read(store: store)
        var dumped = ""
        dump(reading, to: &dumped)
        for text in [String(describing: reading), String(reflecting: reading), dumped] {
            #expect(!text.contains(mdblistTestKey), "verrät den Schlüssel: \(text)")
        }
    }

    @Test func theLiveStoreIsAKeychainStore() {
        #expect(MDBListKeyConfiguration.liveStore is KeychainCredentialStore)
    }
}
