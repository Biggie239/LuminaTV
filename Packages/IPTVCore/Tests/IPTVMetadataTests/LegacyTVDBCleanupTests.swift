import Foundation
import Testing
import IPTVSync
@testable import IPTVMetadata

/// Die Aufräumliste der TheTVDB-Anbindung (B-902, PR 8): Sie löscht genau ihre Liste — und keinen
/// Namen, den 2.0 selbst anlegt (ein solcher Wert verschwände bei jedem Start).
@Suite struct LegacyTVDBCleanupTests {
    private func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let name = "LegacyTVDBCleanupTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    /// Die Namen, die 1.2 bis 1.4 geschrieben haben — als feste Zeichenketten, nicht aus der Liste abgeleitet.
    @Test func theListNamesTheKeysVersions12To14Wrote() {
        #expect(Set(LegacyTVDBCleanup.legacyDefaultsKeys) == [
            "metadataTVDBEnrichmentEnabled", "tvdbTokenGeneration", "tvdbNoticeGeneration",
            "tvdbPopularListAttempt", "tvdbVendFetchedAt", "tvdbVendExpiresIn"
        ])
    }

    /// Die zugesagte Nachbedingung: Danach ist keiner der Alt-Schlüssel mehr da.
    @Test func cleanupRemovesEveryLegacyKey() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        for key in LegacyTVDBCleanup.legacyDefaultsKeys {
            isolated.defaults.set(true, forKey: key)
        }

        LegacyTVDBCleanup.removeLegacyDefaults(defaults: isolated.defaults)

        for key in LegacyTVDBCleanup.legacyDefaultsKeys {
            #expect(isolated.defaults.object(forKey: key) == nil, "\(key) muss weg sein")
        }
    }

    /// **Der wichtigste Fall:** Die Aufräumliste läuft bei jedem Start und darf keinen Wert anfassen,
    /// den 2.0 oder die geteilten Einstellungen selbst anlegen.
    @Test func cleanupLeavesEveryNameOfVersion20Alone() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        var protected = [
            TMDBKeyConfiguration.keyGenerationKey, TMDBKeyConfiguration.noticeGenerationKey,
            TMDBTrendingListLoader.attemptStampKey, "tmdbVendAttestKeyID", "appearanceMode"
        ]
        protected += SourceScopedDefaultsReset.preservedKeys
        for key in protected {
            isolated.defaults.set("wert", forKey: key)
        }

        LegacyTVDBCleanup.removeLegacyDefaults(defaults: isolated.defaults)

        for key in protected {
            #expect(isolated.defaults.string(forKey: key) == "wert", "\(key) darf nicht gelöscht werden")
        }
    }

    /// Kein Name der Liste ist einer, den 2.0 anlegt oder den der quellenbezogene Reset erhält.
    @Test func noListedNameIsOneOfVersion20() {
        let own: Set<String> = [
            TMDBKeyConfiguration.keyGenerationKey, TMDBKeyConfiguration.noticeGenerationKey,
            TMDBTrendingListLoader.attemptStampKey, "tmdbVendAttestKeyID"
        ]
        for key in LegacyTVDBCleanup.legacyDefaultsKeys {
            #expect(!own.contains(key))
            #expect(!SourceScopedDefaultsReset.preservedKeys.contains(key))
        }
    }

    @Test func cleanupIsHarmlessWhenThereIsNothingToRemove() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }

        LegacyTVDBCleanup.removeLegacyDefaults(defaults: isolated.defaults)
        LegacyTVDBCleanup.removeLegacyDefaults(defaults: isolated.defaults)

        for key in LegacyTVDBCleanup.legacyDefaultsKeys {
            #expect(isolated.defaults.object(forKey: key) == nil)
        }
    }

    // MARK: Token

    @Test func theTokenRefIsTheOneVersions12To14Used() {
        #expect(LegacyTVDBCleanup.legacyTokenRef.uuidString == "08F77375-8405-4F18-A0F6-2A355969983C")
    }

    /// Die Löschung trifft nur den alten Platz — nicht den Schlüssel von 2.0, nicht den 1.1-Platz und nicht
    /// den Nutzerschlüssel aus 1.1.
    @Test func tokenRemovalDeletesOnlyTheLegacyPlace() throws {
        let store = InMemoryCredentialStore()
        let secret = Data("geheim".utf8)
        let others = [
            TMDBKeyConfiguration.vendedKeyRef, TMDBKeyConfiguration.legacyVendedKeyRef,
            LegacyTMDBKeychain.credentialRef
        ]
        try store.save(credentialRef: LegacyTVDBCleanup.legacyTokenRef, secret: secret)
        for ref in others {
            try store.save(credentialRef: ref, secret: secret)
        }

        LegacyTVDBCleanup.removeLegacyToken(store: store)

        #expect((try? store.load(credentialRef: LegacyTVDBCleanup.legacyTokenRef)) == nil)
        for ref in others {
            #expect(try store.load(credentialRef: ref) == secret, "\(ref) muss bleiben")
        }
    }

    @Test func tokenRemovalIsHarmlessWithoutAToken() {
        let store = InMemoryCredentialStore()

        LegacyTVDBCleanup.removeLegacyToken(store: store)
        LegacyTVDBCleanup.removeLegacyToken(store: store)

        #expect((try? store.load(credentialRef: LegacyTVDBCleanup.legacyTokenRef)) == nil)
    }
}
