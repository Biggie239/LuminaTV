#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

struct FavoriteWriterVariant: Sendable, CustomTestStringConvertible {
    let prefilled: Bool
    var testDescription: String { "Zeilen \(prefilled ? "vorbelegt" : "leer")" }
}

/// B-908 P5b-2a (Plan §29.7, §29.17.7, §29.21.8): Der Titel-Favorit des Films im Repository. Jeder Test läuft am echten
/// Weg (`setTitleFavorite` mit frischem Repository je Tipp); Ordnung gibt es nur über Haken und Quittungen, nie über Zeit.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten: Schreib-Gate, seine Generation und der gerätelokale Schalter
/// sind ein Zustand im Prozess (`WatchProgressTitleStamp`).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Film, Schreiben (B-908 P5b-2a)") struct TitleFavoriteWrites {
        private func withUserSetting<T>(_ value: Bool, _ body: () async throws -> T) async rethrows -> T {
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(value)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            return try await body()
        }

        // MARK: - Setzen, Entfernen, Absicht

        @Test func tf1SetzenLegtGenauEineZeileMitDemUrsprungAlsAnkerUndDerKennungAn() async throws {
            let bed = try FavoriteBed()
            #expect(try await bed.tap(.on) == .applied)
            let rows = try bed.rows()
            #expect(rows.count == 1)
            let row = try #require(rows.first)
            #expect(row.channelStreamID == "11")
            #expect(row.sourceID == bed.source)
            #expect(row.kind == .vod)
            #expect(row.titleKey == bed.key, "die Kennung kommt über den Trichter in die neue Zeile")
            #expect(row.seriesKey == nil)
        }

        @Test func tf2EntfernenLoeschtAlleMitgliedszeilenAllerFassungen() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            try bed.favorite("12", key: bed.key)
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf3DieAbsichtIstIdempotent() async throws {
            let bed = try FavoriteBed()
            #expect(try await bed.tap(.on) == .applied)
            let afterFirst = try bed.snapshot()
            #expect(try await bed.tap(.on) == .unchanged, "ein zweiter Tipp mit derselben Absicht ändert nichts")
            #expect(try bed.snapshot() == afterFirst)
            #expect(try await bed.tap(.off) == .applied)
            #expect(try await bed.tap(.off) == .unchanged)
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf3bSetzenMitMitgliedAufEinerAnderenFassungAendertNichtsAuchKeinNachstempeln() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("12")
            let before = try bed.snapshot()
            #expect(try await bed.tap(.on, stream: "11") == .unchanged)
            #expect(try bed.snapshot() == before, "keine neue Zeile, und die Kennung der bestehenden bleibt leer")
            #expect(try bed.rows().first?.titleKey == nil)
        }

        @Test func tf4GateZuSchreibtNichts() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(ticket, gate: false) == .rejected(.gate))
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf5SchalterAusSchreibtNichts() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            let before = try bed.snapshot()
            let ticket = await bed.run { bed.ticket(.off) }
            let outcome = try await withUserSetting(false) { try await bed.set(ticket) }
            #expect(outcome == .rejected(.gate))
            #expect(try bed.snapshot() == before)
        }

        // MARK: - Sperre, Kategorie, Deck

        @Test func tf6UrsprungGesperrtLehntOhneZeileAb() async throws {
            let source = UUID()
            let bed = try FavoriteBed(source: source, lock: FavoriteBed.locked(streams: ["11"], source: source))
            #expect(try await bed.tap(.on, stream: "11") == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf7UrsprungMitFremderKennungLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on, stream: "11") }
            try bed.rekey("11", to: "t:fremd")
            #expect(try await bed.set(ticket) == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf8EntfernenLaesstDieZeileEinerGesperrtenFassungStehen() async throws {
            let source = UUID()
            let bed = try FavoriteBed(source: source, lock: FavoriteBed.locked(streams: ["12"], source: source))
            try bed.favorite("11")
            try bed.favorite("12")
            let locked = try bed.snapshot().first { $0.stream == "12" }
            #expect(try await bed.tap(.off, stream: "11") == .applied)
            #expect(try bed.snapshot() == [try #require(locked)], "die gesperrte Fassung bleibt bitgleich")
        }

        @Test func tf11AusgeblendeteKategorieZaehltNichtZumDeck() async throws {
            let bed = try FavoriteBed(versions: ["11"])
            try bed.channel("12", group: "Versteckt")
            try bed.hide("Versteckt")
            try bed.favorite("12")
            let hidden = try bed.snapshot()
            // Die Zeile der ausgeblendeten Fassung ist kein Mitglied: Setzen legt eine eigene Zeile an, Entfernen lässt sie stehen.
            #expect(try await bed.tap(.on) == .applied)
            #expect(try bed.snapshot().count == 2)
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.snapshot() == hidden)
        }

        @Test func tf12DuplikateWerdenAlleGeloescht() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            try bed.favorite("11", key: bed.key)
            try bed.favorite("12")
            #expect(try await bed.tap(.on) == .unchanged)
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf13DerKatalogwechselVorDemTorLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            // Ein neuer Generationsmarker: Die Zeilen der Fassungen gehören zu einer anderen Generation als der des Tickets.
            let context = ModelContext(bed.container)
            let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
            meta.setActiveChannelGeneration(UUID(), for: .vod)
            try context.save()
            #expect(try await bed.set(ticket) == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test func tf13bEinUnsteterMarkerInDerKlammerWirftUndSchreibtNichts() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            let flip = Mutex(0)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.generationReader = { _, _ in
                // Jede Lesung ein anderer Marker: Die Klammer bleibt über alle Versuche unstet.
                flip.withLock { $0 += 1 }
                return UUID()
            }
            await #expect(throws: ChannelCacheError.self) { try await bed.set(ticket, probe: probe) }
            #expect(try bed.rows().isEmpty, "ein Wurf in der Klammer setzt keinen Zustand")
        }

        @Test func tf14AllesGesperrtLehntOhneAbfrageAb() async throws {
            let bed = try FavoriteBed(lock: .lockEverything)
            let reads = Mutex(0)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.read = { _ in reads.withLock { $0 += 1 } }
            let ticket = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(ticket, probe: probe) == .rejected(.lockEverything))
            #expect(reads.withLock { $0 } == 0, "„alles gesperrt“ lehnt ab, bevor etwas gelesen wird")
            #expect(try bed.rows().isEmpty)
        }

        // MARK: - V3 (eng): Der Zustand ist eine Funktion der Zeilenmenge

        @Test func v3_3EineFremdeZeileNachDemEntfernenMachtDenTitelWiederZumFavoriten() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            #expect(try await bed.tap(.off) == .applied)
            try bed.favorite("12")
            let deck = try await bed.deck()
            #expect(TitleFavoriteMembership.isFavorite(rows: try bed.rows(), deck: deck))
        }

        @Test func v3_4EineFremdeZeileVorDemEntfernenWirdMitEntfernt() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            try bed.favorite("12")
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.rows().isEmpty)
        }

        @Test func v3_5SetzenMitVorhandenemMitgliedLaesstAlleZeilenBitgleich() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            try bed.favorite("12", key: bed.key)
            try bed.favorite("11", key: "t:fremd")
            let before = try bed.snapshot()
            #expect(try await bed.tap(.on, stream: "12") == .unchanged)
            #expect(try bed.snapshot() == before)
        }

        @Test func v3_6EineNachDerMitgliederlesungEingefuegteFremdeZeileBleibtNachOffStehen() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = { _ = try? bed.favorite("12") }
            #expect(try await bed.tap(.off, probe: probe) == .applied)
            #expect(try bed.rows().map(\.channelStreamID) == ["12"], "gelöscht wird nur, was gelesen wurde")
        }

        @Test func v3_7EineNachDerMitgliederlesungGeloeschteZeileLaesstOffOhneFehlzustandEnden() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            try bed.favorite("12")
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = {
                let context = ModelContext(bed.container)
                if let row = try? context.fetch(FetchDescriptor<FavoriteChannel>()).first(where: { $0.channelStreamID == "11" }) {
                    context.delete(row)
                    try? context.save()
                }
            }
            let outcome = try await bed.tap(.off, probe: probe)
            #expect(outcome == .applied)
            #expect(try bed.rows().isEmpty)
            // Kein Fehlzustand: Der nächste Tipp läuft normal.
            #expect(try await bed.tap(.on) == .applied)
            #expect(try bed.rows().count == 1)
        }

        // MARK: - Schreiber-Tabelle W12 und W13

        @Test(arguments: [FavoriteWriterVariant(prefilled: false), FavoriteWriterVariant(prefilled: true)])
        func w12UndW13BeiGeschlossenemGateBleibenAlleKennungenUnveraendert(_ variant: FavoriteWriterVariant) async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11", key: variant.prefilled ? bed.key : nil)
            try bed.favorite("12")
            let before = try bed.snapshot()
            for intent in [TitleFavoriteTicket.Intent.on, .off] {
                let ticket = await bed.run { bed.ticket(intent) }
                #expect(try await bed.set(ticket, gate: false) == .rejected(.gate))
                #expect(try bed.snapshot() == before)
            }
            if !variant.prefilled { #expect(try bed.rows().allSatisfy { $0.titleKey == nil }) }
        }

        // MARK: - TB-F1: Die Migration lässt Filmzeilen bitgleich

        @Test func tbF1BeideMigrationsstufenLassenFilmzeilenBitgleichAuchBeiGleicherStreamKennungEinerSerie() async throws {
            let bed = try FavoriteBed(versions: [])
            // Eine Serien-Katalogzeile mit derselben Stream-Kennung wie der Film-Favorit und einem Serienschlüssel.
            let context = ModelContext(bed.container)
            context.insert(CachedChannel(
                streamID: "S1", name: "Folge", groupTitle: "Serien", kind: .series, sourceID: bed.source, seriesKey: "serie",
                generation: bed.generation
            ))
            try context.save()
            let film = try bed.favorite("S1", key: bed.key)
            let legacyEpisode = try bed.favorite("S1", kind: .series)
            let before = try bed.snapshot().first { $0.id == film }
            let repository = FavoriteRepository.make(modelContainer: bed.container)

            let migrated = try await repository.migrateLegacyEpisodeFavorites(sourceID: bed.source)
            #expect(migrated == 1, "die Alt-Zeile der Art Serie wird migriert (der Beleg, dass die Stufe lief)")
            let refreshed = try await repository.refreshMigratedSeriesFavorites(sourceID: bed.source)
            #expect(refreshed == 0)

            let after = try bed.snapshot()
            #expect(after.first { $0.id == film } == before, "die Filmzeile ist bitgleich")
            #expect(after.first { $0.id == legacyEpisode }?.seriesKey == "serie")
        }

        // MARK: - Abschnitt und Abfragen

        @Test @MainActor func derAbschnittLaeuftNichtAufDemHauptfaden() async throws {
            let bed = try FavoriteBed()
            let sectionOnMain = Mutex<Bool?>(nil)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = { sectionOnMain.withLock { $0 = Thread.isMainThread } }
            // Das Repository entsteht auf dem Hauptakteur (wie in der App); bis zu seinem ersten `await` liefe es dort.
            let repository = FavoriteRepository.make(modelContainer: bed.container)
            let ticket = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(ticket, probe: probe, repository: repository) == .applied)
            #expect(sectionOnMain.withLock { $0 } == false, "Lesung, Anmeldung und Speichern liegen hinter dem Tor-await")
        }

        @Test func nachDerAnnahmeFolgtKeineLesungUndImTorGibtEsGenauDieErwartetenLesungen() async throws {
            let bed = try FavoriteBed()
            let reads = Mutex<[TitleFavoriteRead]>([])
            let readsAtAccept = Mutex<Int?>(nil)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.read = { read in reads.withLock { $0.append(read) } }
            probe.afterAccept = { readsAtAccept.withLock { $0 = reads.withLock { $0.count } } }
            #expect(try await bed.tap(.on, probe: probe) == .applied)
            #expect(reads.withLock { $0 } == [.deckAttempt, .favoriteRows, .sourceExists])
            #expect(readsAtAccept.withLock { $0 } == 3, "im Abschnitt kommt keine Lesung mehr hinzu")

            reads.withLock { $0 = [] }
            #expect(try await bed.tap(.off, probe: probe) == .applied)
            #expect(reads.withLock { $0 } == [.deckAttempt, .favoriteRows], "Entfernen prüft die Quelle nicht")
        }
    }
}
#endif
