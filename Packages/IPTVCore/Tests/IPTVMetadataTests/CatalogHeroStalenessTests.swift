import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Die Einstufung eines gespeicherten Kopfes gegen den aktuellen Schlüssel. Jedes Schlüsselfeld wird
/// einzeln geändert; dem Schlüssel ein Feld hinzuzufügen, ohne es hier zu kennen, macht den
/// Zählertest rot.
@Suite("CatalogHeroCacheKey · Einstufung")
struct CatalogHeroStalenessTests {
    private let sourceID = UUID()
    private let generation = UUID()
    private let trend = Date(timeIntervalSince1970: 1_700_000_000.5)

    /// Baut einen Schlüssel aus dem Grundstand; jede Änderung ist ein benannter Parameter.
    private func key(
        sourceID: UUID? = nil, kind: ChannelKind = .vod, generation: UUID?? = nil,
        derivation: Int = 0, trend: Date?? = nil, language: String = "de-DE",
        hidden: [String] = [], start: String = "a", artwork: Bool = true, information: Bool = true,
        apiKey: Bool = false, tmdbKey: Bool = false, lockFingerprint: String? = nil, titleBundling: Bool? = nil
    ) -> CatalogHeroCacheKey {
        CatalogHeroCacheKey(
            sourceID: sourceID ?? self.sourceID, kind: kind, catalogGeneration: generation ?? self.generation,
            derivationVersion: derivation, trendFetchedAt: trend ?? self.trend,
            contentLanguage: language, hiddenGroups: hidden, startGroups: start,
            allowsArtwork: artwork, allowsInformation: information, hasAPIKey: apiKey, hasTMDBKey: tmdbKey,
            lockFingerprint: lockFingerprint, titleBundling: titleBundling
        )
    }

    @Test func gleicherSchluesselIstFrisch() {
        #expect(CatalogHeroCacheKey.staleness(stored: key(), current: key()) == .fresh)
    }

    @Test func nurDieTrendlisteIstTrendOnlyInAllenVierKombinationen() {
        let anderes = Date(timeIntervalSince1970: 1_700_100_000)
        let faelle: [(Date?, Date?)] = [(trend, anderes), (trend, nil), (nil, trend)]
        for (gespeichert, aktuell) in faelle {
            #expect(
                CatalogHeroCacheKey.staleness(stored: key(trend: .some(gespeichert)), current: key(trend: .some(aktuell)))
                    == .trendOnly
            )
        }
        // Gleich: frisch, auch wenn beide nil sind.
        #expect(CatalogHeroCacheKey.staleness(stored: key(trend: .some(nil)), current: key(trend: .some(nil))) == .fresh)
    }

    /// B-980: Katalogstand, ausgeblendete und Start-Kategorien deckt die Prüfung gegen den Katalog ab.
    @Test func katalogUndKategorienwahlSindPruefbarAuchZusammenMitDerTrendliste() {
        let anderes = Date(timeIntervalSince1970: 1_700_100_000)
        let abweichungen: [(String, CatalogHeroCacheKey)] = [
            ("catalogGeneration", key(generation: .some(UUID()))),
            ("catalogGeneration nil", key(generation: .some(nil))),
            ("hiddenGroups", key(hidden: ["Alpha"])),
            ("startGroups", key(start: "b")),
            ("alle drei", key(generation: .some(UUID()), hidden: ["Alpha"], start: "b")),
            ("mit Trendliste", key(generation: .some(UUID()), trend: .some(anderes))),
        ]
        for (feld, anders) in abweichungen {
            #expect(CatalogHeroCacheKey.staleness(stored: key(), current: anders) == .verifiable, "\(feld)")
            #expect(CatalogHeroCacheKey.staleness(stored: anders, current: key()) == .verifiable, "\(feld) umgekehrt")
        }
    }

    /// Ein geänderter Sperrstand bleibt hart, auch wenn zugleich ein Import lief.
    @Test func sperrstandPlusKatalogIstHart() {
        #expect(
            CatalogHeroCacheKey.staleness(
                stored: key(), current: key(generation: .some(UUID()), lockFingerprint: "abc")
            ) == .hard
        )
    }

    @Test func jedesAndereFeldEinzelnIstHart() {
        let abweichungen: [(String, CatalogHeroCacheKey)] = [
            ("sourceID", key(sourceID: UUID())),
            ("kind", key(kind: .series)),
            ("derivationVersion", key(derivation: 5)),
            ("contentLanguage", key(language: "en-US")),
            ("allowsArtwork", key(artwork: false)),
            ("allowsInformation", key(information: false)),
            ("hasAPIKey", key(apiKey: true)),
            // B-902 PR 4b: Ein Kopf von vor dem Eintreffen des TMDB-Schlüssels trägt Anbieterbilder.
            ("hasTMDBKey", key(tmdbKey: true)),
            // B-876 PR 7a: ein Kopf unter greifender Sperre ist ein anderer Kopf als der offene.
            ("lockFingerprint", key(lockFingerprint: "abc")),
            // B-908 P6-5-1: Neuzugänge nach Titel gebündelt (Betriebsart der Titel-Listen).
            ("titleBundling", key(titleBundling: true)),
        ]
        for (feld, anders) in abweichungen {
            #expect(CatalogHeroCacheKey.staleness(stored: key(), current: anders) == .hard, "\(feld)")
            #expect(CatalogHeroCacheKey.staleness(stored: anders, current: key()) == .hard, "\(feld) umgekehrt")
        }
    }

    @Test func trendPlusEinAnderesFeldIstHart() {
        let anderes = Date(timeIntervalSince1970: 1_700_100_000)
        #expect(
            CatalogHeroCacheKey.staleness(
                stored: key(), current: key(trend: .some(anderes), language: "en-US")
            ) == .hard
        )
        #expect(
            CatalogHeroCacheKey.staleness(stored: key(), current: key(trend: .some(nil), apiKey: true)) == .hard
        )
    }

    @Test func zweiVerschiedeneSperrAbdruckeSindHart() {
        #expect(
            CatalogHeroCacheKey.staleness(stored: key(lockFingerprint: "a"), current: key(lockFingerprint: "b"))
                == .hard
        )
    }

    /// Wächter: Das Alphabet oben kennt vierzehn Felder (dreizehn plus `trendFetchedAt`, seit B-902 PR 4b mit `hasTMDBKey`, seit B-908 P6-5-1 mit `titleBundling`). Bekommt der
    /// Schlüssel ein weiteres, muss dieser Test — und das Alphabet — bewusst erweitert werden.
    @Test func derSchluesselHatGenauDieBekanntenFelder() {
        #expect(Mirror(reflecting: key()).children.count == 14)
    }
}
