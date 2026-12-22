import Foundation
import IPTVSync
import Testing
@testable import IPTVKeyVending
@testable import IPTVMetadata

/// **Die Aufräumliste trifft keinen neuen Namen** (B-902, Plan 6.2, Risiko R4): Ein 1.4-Build auf demselben
/// Gerät löscht bei jedem Start die Merker von 1.1 (`LegacyTMDBKeychain.legacyDefaultsKeys`). Trüge einer
/// der Namen des neuen Abholwegs denselben Namen, ginge sein Wert dabei verloren; die Attest-Kennung
/// dagegen muss **bleiben** — sie ist die der Installation.
@Suite struct KeyVendingDefaultsNamesTests {
    @Test func noNameOfTheNewPathIsOnTheCleanupList() {
        let neuer = VendedKeyState.Keys.allTMDBNames + [
            TMDBKeyConfiguration.keyGenerationKey, TMDBKeyConfiguration.noticeGenerationKey,
        ]
        for name in neuer where name != VendedKeyState.attestKeyIDDefaultsKey {
            #expect(!LegacyTMDBKeychain.legacyDefaultsKeys.contains(name), "\(name) stünde auf der Aufräumliste")
        }
        #expect(!LegacyTMDBKeychain.legacyDefaultsKeys.contains(VendedKeyState.attestKeyIDDefaultsKey))
    }

    @Test func theNewNamesAreFixedStrings() {
        #expect(VendedKeyState.Keys.tmdb.attestKeyID == "tmdbVendAttestKeyID")
        #expect(VendedKeyState.Keys.tmdb.fetchedAt == "tmdbKeyVendFetchedAt")
        #expect(VendedKeyState.Keys.tmdb.expiresIn == "tmdbKeyVendExpiresIn")
        #expect(TMDBKeyConfiguration.keyGenerationKey == "tmdbKeyGeneration")
        #expect(TMDBKeyConfiguration.noticeGenerationKey == "tmdbKeyNoticeGeneration")
    }

    /// Die Nachbedingung am echten Ablauf: Nach dem Aufräumen des 1.1-Bestands stehen alle Werte des neuen
    /// Wegs — und die Attest-Kennung — unverändert da.
    @Test func cleanupLeavesEveryValueOfTheNewPathAlone() throws {
        let name = "KeyVendingDefaultsNamesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let neuer = VendedKeyState.Keys.allTMDBNames + [
            TMDBKeyConfiguration.keyGenerationKey, TMDBKeyConfiguration.noticeGenerationKey,
        ]
        for key in neuer { defaults.set("wert-\(key)", forKey: key) }
        for key in LegacyTMDBKeychain.legacyDefaultsKeys { defaults.set("alt", forKey: key) }

        LegacyTMDBKeychain.removeLegacyDefaults(defaults: defaults)

        for key in neuer { #expect(defaults.string(forKey: key) == "wert-\(key)", "\(key) blieb nicht erhalten") }
        for key in LegacyTMDBKeychain.legacyDefaultsKeys { #expect(defaults.object(forKey: key) == nil) }
    }

    /// Die Zähler überleben den quellenbezogenen Reset und stehen nicht unter dessen Löschnamen.
    @Test func theCountersAreOnThePreservedListOnly() {
        for key in [TMDBKeyConfiguration.keyGenerationKey, TMDBKeyConfiguration.noticeGenerationKey] {
            #expect(SourceScopedDefaultsReset.preservedKeys.contains(key), "\(key) fehlt bei den erhaltenen")
            #expect(!SourceScopedDefaultsReset.keys.contains(key), "\(key) steht bei den gelöschten")
            #expect(!SourceScopedDefaultsReset.matches(key))
        }
    }
}
