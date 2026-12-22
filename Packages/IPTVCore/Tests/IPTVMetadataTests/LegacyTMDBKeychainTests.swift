import Foundation
import Testing
@testable import IPTVMetadata

/// Was von der TMDB-Anbindung bleibt (B-822, PR 6): die Kennung des Schlüsselbund-Eintrags und das
/// Aufräumen der gerätelokalen Merker.
@Suite struct LegacyTMDBKeychainTests {
    private func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let name = "LegacyTMDBKeychainTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    /// Die Kennung ist die, unter der Version 1.1 den Schlüssel abgelegt hat — und die der App-Reset
    /// verschont (`AppResetController`). Ändert sie sich, fände der Reset den Eintrag nicht mehr und
    /// löschte ihn samt der iCloud-Kopie auf den 1.1-Geräten des Nutzers.
    @Test func theCredentialRefIsTheOneVersion11Wrote() {
        #expect(LegacyTMDBKeychain.credentialRef.uuidString == "A6E1F5A0-6C1B-4B7E-9E56-9C1D8B9F0A11")
    }

    /// Die zugesagte Nachbedingung: Danach ist keiner der Alt-Schlüssel mehr da.
    @Test func cleanupRemovesEveryLegacyKey() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        for key in LegacyTMDBKeychain.legacyDefaultsKeys {
            isolated.defaults.set(true, forKey: key)
        }

        LegacyTMDBKeychain.removeLegacyDefaults(defaults: isolated.defaults)

        for key in LegacyTMDBKeychain.legacyDefaultsKeys {
            #expect(isolated.defaults.object(forKey: key) == nil, "\(key) muss weg sein")
        }
    }

    /// Die frühere Anreicherungs-Auswahl, die Schlüssel-Generation und die Zeitstempel des
    /// TMDB-Abholwegs stehen auf der Liste — als feste Namen, wie Version 1.0/1.1 sie geschrieben hat.
    @Test func theListNamesTheKeysVersion11Wrote() {
        #expect(Set(LegacyTMDBKeychain.legacyDefaultsKeys) == [
            "tmdbEnrichmentEnabled", "tmdbArtworkEnrichmentEnabled", "tmdbInformationEnrichmentEnabled",
            "tmdbCreditsEnrichmentEnabled", "tmdbCredentialGeneration", "tmdbVendFetchedAt", "tmdbVendExpiresIn"
        ])
    }

    /// **Der wichtigste Fall:** Die Attest-Kennung gehört dem TMDB-Abholweg von 2.0. Räumte das
    /// Aufräumen sie weg, bescheinigte sich jedes aktualisierte Gerät ohne Not neu.
    @Test func cleanupKeepsTheSharedAttestKeyID() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        isolated.defaults.set("kennung-aus-1.1", forKey: "tmdbVendAttestKeyID")
        isolated.defaults.set(1_700_000_000.0, forKey: "tmdbVendFetchedAt")

        LegacyTMDBKeychain.removeLegacyDefaults(defaults: isolated.defaults)

        #expect(isolated.defaults.string(forKey: "tmdbVendAttestKeyID") == "kennung-aus-1.1")
        #expect(isolated.defaults.object(forKey: "tmdbVendFetchedAt") == nil)
        #expect(!LegacyTMDBKeychain.legacyDefaultsKeys.contains("tmdbVendAttestKeyID"))
    }

    /// Das Aufräumen läuft bei JEDEM Start und darf deshalb nichts anderes anfassen — namentlich nicht
    /// die Werte des 2.0-Abholwegs.
    @Test func cleanupLeavesEveryOtherKeyAlone() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        isolated.defaults.set("dunkel", forKey: "appearanceMode")
        isolated.defaults.set(3, forKey: "tmdbKeyGeneration")
        isolated.defaults.set(2, forKey: "tmdbKeyNoticeGeneration")
        isolated.defaults.set(1_700_000_000.0, forKey: "tmdbTrendingListAttempt")

        LegacyTMDBKeychain.removeLegacyDefaults(defaults: isolated.defaults)

        #expect(isolated.defaults.string(forKey: "appearanceMode") == "dunkel")
        #expect(isolated.defaults.integer(forKey: "tmdbKeyGeneration") == 3)
        #expect(isolated.defaults.integer(forKey: "tmdbKeyNoticeGeneration") == 2)
        #expect(isolated.defaults.double(forKey: "tmdbTrendingListAttempt") == 1_700_000_000.0)
    }

    /// Der Aufruf steht am Start und läuft damit wieder und wieder — auf einem Gerät, das nie einen
    /// der Werte hatte, genauso wie auf einem, das schon aufgeräumt wurde.
    @Test func cleanupIsHarmlessWhenThereIsNothingToRemove() throws {
        let isolated = try isolatedDefaults()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }

        LegacyTMDBKeychain.removeLegacyDefaults(defaults: isolated.defaults)
        LegacyTMDBKeychain.removeLegacyDefaults(defaults: isolated.defaults)

        for key in LegacyTMDBKeychain.legacyDefaultsKeys {
            #expect(isolated.defaults.object(forKey: key) == nil)
        }
    }
}
