import Foundation
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Die Ablage des TMDB-Schlüssels von 2.0 (B-902, PR 3): speichern, verwerfen, Generation nur bei echtem
/// Wechsel, nichts Leeres — und das Entfernen des 1.1-Platzes, das den neuen Platz und den Nutzerschlüssel
/// von 1.1 nie berührt.
@Suite struct TMDBKeyConfigurationTests {
    private func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let name = "TMDBKeyConfigurationTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    // MARK: - Speichern und Verwerfen

    @Test func aSavedKeyIsReadBackAndResolvedWithItsFingerprint() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()

        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-1", store: store, defaults: isolated.defaults)

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == "tmdb-key-1")
        let resolved = try #require(TMDBKeyConfiguration.resolvedKey(store: store))
        #expect(resolved.apiKey == "tmdb-key-1")
        #expect(resolved.fingerprint == TMDBKeyConfiguration.fingerprint(of: "tmdb-key-1"))
    }

    @Test func theFingerprintIsSixteenHexDigitsAndNotTheKey() {
        let abdruck = TMDBKeyConfiguration.fingerprint(of: "tmdb-key-1")

        #expect(abdruck.count == 16)
        #expect(abdruck.allSatisfy { $0.isHexDigit })
        #expect(!abdruck.contains("tmdb-key"))
        #expect(abdruck != TMDBKeyConfiguration.fingerprint(of: "tmdb-key-2"))
    }

    @Test func theKeyLivesInTheNewSlotOnly() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()

        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-1", store: store, defaults: isolated.defaults)

        #expect(TMDBKeyConfiguration.vendedKeyRef.uuidString == "5E0B7C3A-91D4-4F6B-B2A8-3C7E19D0F4A6")
        #expect(TMDBKeyConfiguration.vendedKeyRef != TMDBKeyConfiguration.legacyVendedKeyRef)
        #expect(TMDBKeyConfiguration.vendedKeyRef != LegacyTMDBKeychain.credentialRef)
        #expect((try? store.load(credentialRef: TMDBKeyConfiguration.legacyVendedKeyRef)) == nil)
        #expect((try? store.load(credentialRef: LegacyTMDBKeychain.credentialRef)) == nil)
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func anEmptyKeyIsNotStored(_ leer: String) throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()

        try TMDBKeyConfiguration.saveVendedKey(leer, store: store, defaults: isolated.defaults)

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil)
        #expect(TMDBKeyConfiguration.resolvedKey(store: store) == nil)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 0, "kein Wechsel, kein Zählen")
    }

    @Test func anEmptyKeyDoesNotOverwriteAStoredOne() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()
        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-1", store: store, defaults: isolated.defaults)

        try TMDBKeyConfiguration.saveVendedKey("  ", store: store, defaults: isolated.defaults)

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == "tmdb-key-1")
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 1)
    }

    @Test func surroundingWhitespaceIsDroppedOnSave() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()

        try TMDBKeyConfiguration.saveVendedKey(" tmdb-key-1\n", store: store, defaults: isolated.defaults)

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == "tmdb-key-1")
    }

    // MARK: - Generation nur bei echtem Wechsel

    @Test func theGenerationCountsOnlyRealChanges() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()
        let defaults = isolated.defaults
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: defaults) == 0)

        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-1", store: store, defaults: defaults)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: defaults) == 1, "neu abgelegt")

        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-1", store: store, defaults: defaults)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: defaults) == 1, "derselbe Schlüssel: kein Wechsel")

        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-2", store: store, defaults: defaults)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: defaults) == 2, "anderer Schlüssel: Wechsel")

        TMDBKeyConfiguration.removeVendedKey(store: store, defaults: defaults)
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: defaults) == 3, "verworfen: Wechsel")

        TMDBKeyConfiguration.removeVendedKey(store: store, defaults: defaults)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: defaults) == 3, "nichts mehr da: kein Wechsel")
    }

    @Test func theNoticeGenerationIsASeparateCounter() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }

        TMDBKeyConfiguration.bumpNoticeGeneration(defaults: isolated.defaults)

        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 1)
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 0)
        #expect(TMDBKeyConfiguration.keyGenerationKey != TMDBKeyConfiguration.noticeGenerationKey)
    }

    // MARK: - Der 1.1-Platz

    /// **Nachbedingung: Der 1.1-Platz ist leer** — und sonst nichts angefasst: weder der neue Platz noch der
    /// Nutzerschlüssel von 1.1.
    @Test func removingTheLegacySlotTouchesNothingElse() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: TMDBKeyConfiguration.legacyVendedKeyRef, secret: Data("alt-ausgeliefert".utf8))
        try store.save(credentialRef: LegacyTMDBKeychain.credentialRef, secret: Data("nutzer-schluessel".utf8))
        try TMDBKeyConfiguration.saveVendedKey("tmdb-key-1", store: store, defaults: isolated.defaults)

        TMDBKeyConfiguration.removeLegacyVendedKey(store: store)

        #expect((try? store.load(credentialRef: TMDBKeyConfiguration.legacyVendedKeyRef)) == nil, "der 1.1-Platz ist leer")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == "tmdb-key-1", "der neue Platz bleibt")
        #expect(
            (try? store.load(credentialRef: LegacyTMDBKeychain.credentialRef)).flatMap { String(data: $0, encoding: .utf8) }
                == "nutzer-schluessel",
            "der Nutzerschlüssel von 1.1 bleibt"
        )
        #expect(TMDBKeyConfiguration.keyGeneration(defaults: isolated.defaults) == 1, "kein Wechsel des 2.0-Schlüssels")
    }

    @Test func removingTheLegacySlotTwiceIsHarmless() {
        let store = InMemoryCredentialStore()

        TMDBKeyConfiguration.removeLegacyVendedKey(store: store)
        TMDBKeyConfiguration.removeLegacyVendedKey(store: store)

        #expect((try? store.load(credentialRef: TMDBKeyConfiguration.legacyVendedKeyRef)) == nil)
    }

    @Test func theLegacySlotIsTheOneVersion11Wrote() {
        #expect(TMDBKeyConfiguration.legacyVendedKeyRef.uuidString == "C4B2D9E7-3F81-4A26-8D5C-7E0A1B4F62D3")
    }
}
