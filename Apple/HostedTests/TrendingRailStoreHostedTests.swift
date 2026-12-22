import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-822 PR 7, B-902 PR 6** — der Sitzungsspeicher der Trend-Reihen: Datei lesen, einmal am Tag im
/// Hintergrund nachholen, bei jedem Fehler die vorhandene Datei stehen lassen, ohne Zugangsmittel still
/// sein, und die Dateien früherer Fassungen (TMDB 1.1, TheTVDB) nie lesen.
@Suite @MainActor struct TrendingRailStoreHostedTests {
    private typealias Aufbau = TrendingRailHostedFixture.Aufbau

    private nonisolated static func makeDefaults(suiteName: String) -> UserDefaults {
        TrendingRailHostedFixture.makeDefaults(suiteName: suiteName)
    }

    private func freshDefaults() throws -> String { try TrendingRailHostedFixture.freshDefaults() }

    private func aufbau(
        token: Bool = true, status: Int = 200, netzFehler: Bool = false, defaults suiteName: String? = nil,
        zweiteAnfrageKaputt: Bool = false
    ) throws -> Aufbau {
        try TrendingRailHostedFixture.aufbau(
            token: token, status: status, netzFehler: netzFehler, defaults: suiteName,
            zweiteAnfrageKaputt: zweiteAnfrageKaputt
        )
    }

    private func gueltigeListe(fetchedAt: Date = Date()) -> TrendingWeekSnapshot {
        TrendingRailHostedFixture.gueltigeListe(fetchedAt: fetchedAt)
    }

    private func warteAufAbruf(_ store: TrendingRailStore, revision: Int) async throws {
        try await TrendingRailHostedFixture.warteAufAbruf(store, revision: revision)
    }

    // MARK: - Lesen

    @Test func aValidPopularFileIsShown() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let liste = gueltigeListe()
        try await aufbau.fileStore.write(liste)

        #expect(await aufbau.store.cachedList() == liste)
    }

    /// Die Beliebtheitsdatei von TheTVDB (Marker `tvdb-popular`) liegt unter ihrem alten Namen und wird
    /// nie gelesen — auch dann nicht, wenn sie sonst gültig aussähe.
    @Test func anOldTheTVDBFileIsNeverRead() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        try FileManager.default.createDirectory(at: aufbau.directory, withIntermediateDirectories: true)
        let alt = Data("""
        {"fetchedAt":"\(ISO8601DateFormatter().string(from: Date()))","contentLanguage":"de-DE",
         "series":[],"movies":[{"id":7,"title":"Alt","aliases":[],"posterPath":"https://artworks.thetvdb.com/p.jpg"}]}
        """.utf8)
        try alt.write(to: aufbau.directory.appending(path: TrendingListFileStore.legacyTVDBFileName))

        #expect(await aufbau.store.cachedList() == nil)
    }

    /// Eine Liste gilt nur in ihrer Inhaltssprache (lokale Titel): Eine englische Liste erscheint bei
    /// deutscher Oberfläche nicht.
    @Test func aListInAnotherContentLanguageIsNotShown() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let englisch = TrendingWeekSnapshot(
            fetchedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
            contentLanguage: MetadataContentLanguage.english.rawValue, movies: gueltigeListe().movies, series: []
        )
        try await aufbau.fileStore.write(englisch)

        #expect(await aufbau.store.cachedList() == nil)
    }

    @Test func anOldTMDBFileIsNeverRead() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        try FileManager.default.createDirectory(at: aufbau.directory, withIntermediateDirectories: true)
        let alt = Data("""
        {"fetchedAt":"\(ISO8601DateFormatter().string(from: Date()))","contentLanguage":"de-DE",
         "series":[],"movies":[{"tmdbID":1,"title":"Alt","posterPath":"https://image.tmdb.org/p.jpg"}]}
        """.utf8)
        try alt.write(to: aufbau.directory.appending(path: TrendingListFileStore.legacyFileName))

        #expect(await aufbau.store.cachedList() == nil)
    }

    /// B-826 E1: Acht Tage alt ist nicht mehr frisch, aber noch anzeigbar.
    @Test func aFileOfEightDaysIsStillShown() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let liste = gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(liste)

        #expect(await aufbau.store.cachedList() == liste)
    }

    @Test func aFileOfTwentyNineDaysIsNotShown() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        try await aufbau.fileStore.write(gueltigeListe(fetchedAt: Date().addingTimeInterval(-29 * 24 * 3600)))

        #expect(await aufbau.store.cachedList() == nil)
    }

    // MARK: - Abruf

    @Test func aSuccessfulFetchWritesTheFileAndRaisesTheRevision() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        aufbau.store.refreshIfNeeded()
        try await warteAufAbruf(aufbau.store, revision: 0)

        #expect(aufbau.store.revision == 1)
        #expect(aufbau.anfragen.stand == 2, "eine Seite je Art")
        let gelesen = await aufbau.fileStore.read(contentLanguage: MetadataContentLanguage.german.rawValue)
        #expect(gelesen?.movies.map(\.id) == [7])
        #expect(await aufbau.store.cachedList() == gelesen)
    }

    @Test(arguments: [401, 429, 500])
    func aFailedFetchKeepsTheStoredFileAndTheRevision(status: Int) async throws {
        let aufbau = try aufbau(status: status)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let vorhanden = gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(vorhanden)

        aufbau.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        #expect(aufbau.anfragen.stand >= 1, "Voraussetzung: der Abruf lief")
        #expect(aufbau.store.revision == 0)
        #expect(
            await aufbau.fileStore.read(
                contentLanguage: MetadataContentLanguage.german.rawValue, now: vorhanden.fetchedAt
            ) == vorhanden,
            "die letzte Datei bleibt unberührt"
        )
    }

    /// Die erste Antwort gelingt, die zweite scheitert. Weitere Aufrufe des Stores —
    /// auch nach einem neu gebauten Store mit demselben Speicher — wiederholen den Lauf nicht, und die
    /// vorhandene Datei bleibt unverändert.
    @Test func aFailureOnTheSecondRequestSpendsTheDayAndLeavesTheFileAlone() async throws {
        let defaults = try freshDefaults()
        let erster = try aufbau(defaults: defaults, zweiteAnfrageKaputt: true)
        defer { try? FileManager.default.removeItem(at: erster.directory) }
        let vorhanden = gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await erster.fileStore.write(vorhanden)

        erster.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        erster.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(erster.anfragen.stand == 2, "ein Lauf, nicht zwei")

        // Neustart: neuer Store und neuer Lader, derselbe gerätelokale Speicher, dieselbe Datei.
        let zweiter = try aufbau(defaults: defaults)
        defer { try? FileManager.default.removeItem(at: zweiter.directory) }
        try await zweiter.fileStore.write(vorhanden)
        zweiter.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        #expect(zweiter.anfragen.stand == 0, "nach dem Neustart keine weiteren Aufrufe")
        #expect(zweiter.store.revision == 0)
        #expect(
            await erster.fileStore.read(
                contentLanguage: MetadataContentLanguage.german.rawValue, now: vorhanden.fetchedAt
            ) == vorhanden
        )
    }

    @Test func aNetworkErrorKeepsTheStoredFile() async throws {
        let aufbau = try aufbau(netzFehler: true)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let vorhanden = gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(vorhanden)

        aufbau.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        #expect(aufbau.store.revision == 0)
        #expect(
            await aufbau.fileStore.read(
                contentLanguage: MetadataContentLanguage.german.rawValue, now: vorhanden.fetchedAt
            ) == vorhanden
        )
    }

    @Test func withoutAnAccessNothingHappens() async throws {
        let aufbau = try aufbau(token: false)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        aufbau.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        #expect(aufbau.anfragen.stand == 0, "kein Netz")
        #expect(aufbau.store.revision == 0)
        #expect(await aufbau.store.cachedList() == nil)
        #expect(!FileManager.default.fileExists(atPath: aufbau.directory.path), "nichts geschrieben")
    }

    // MARK: - Abgleich

    @Test func theMatchesAreUnknownUntilTheComparisonRanThenTheRevisionRises() async throws {
        let aufbau = try aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let liste = gueltigeListe()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()
        let quelle = UUID()

        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: quelle, catalogGeneration: 0
        ) == nil, "ohne Abgleich zeigen die Reihen nichts")

        await aufbau.store.warmResolutions(sourceID: quelle, catalogGeneration: 0)
        #expect(aufbau.store.revision == 1)
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: quelle, catalogGeneration: 0
        )?.isEmpty == true, "leerer Katalog: keine Treffer, aber ein Ergebnis")

        await aufbau.store.warmResolutions(sourceID: quelle, catalogGeneration: 0)
        #expect(aufbau.store.revision == 1, "derselbe Stand wird nicht noch einmal abgeglichen")
    }

    // MARK: - Lese-Tor und Startseiten-Blatt (B-902 PR 6)

    /// Ist das Lese-Tor zu (Policy), liest der Store auch eine fällige Liste nicht und ruft nichts ab.
    /// Die Gegenprobe (offen) belegt, dass derselbe Aufbau sonst abruft.
    @Test func withAClosedGateADueListIsNeitherReadNorFetched() async throws {
        for offen in [true, false] {
            let flag = TrendingRailHostedFixture.Flag(offen)
            var seams = TrendingRailHostedFixture.Seams()
            seams.isReadAllowed = { flag.value }
            let aufbau = try TrendingRailHostedFixture.aufbau(seams: seams)
            defer { try? FileManager.default.removeItem(at: aufbau.directory) }
            try await aufbau.fileStore.write(gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600)))

            await aufbau.store.refreshIfDue()
            try await Task.sleep(for: .milliseconds(400))

            if offen {
                #expect(aufbau.anfragen.stand > 0, "Gegenprobe: offen ruft ab")
            } else {
                #expect(aufbau.anfragen.stand == 0, "zu: kein Transportaufruf")
                #expect(await aufbau.store.cachedList() == nil)
            }
        }
    }

    /// Ohne Schlüssel erscheint eine **gespeicherte** Liste trotzdem (Cache vor Netz); nur der Abruf
    /// unterbleibt, ohne etwas zu verbuchen.
    @Test func aStoredListIsShownWithoutAnAccessAndNothingIsBooked() async throws {
        let suite = try freshDefaults()
        let aufbau = try aufbau(token: false, defaults: suite)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let liste = gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(liste)

        await aufbau.store.refreshIfDue()
        try await Task.sleep(for: .milliseconds(300))

        #expect(await aufbau.store.cachedList() == liste, "die gespeicherte Liste bleibt sichtbar")
        #expect(aufbau.anfragen.stand == 0)
        #expect(Self.makeDefaults(suiteName: suite).dictionary(forKey: TMDBTrendingListLoader.attemptStampKey) == nil)
    }

    /// Das Blatt „Startseite anpassen" bietet die Trend-Zeilen immer an (kein Opt-in mehr).
    @Test func theCustomizeSheetAlwaysOffersTheTrendingRows() {
        let angeboten = HomeSectionLabel.offeredSections
        #expect(angeboten == HomeSection.allCases)
        #expect(angeboten.contains(.trendingMovies) && angeboten.contains(.trendingSeries))
    }

    /// Die vorläufigen Überschriften (F13): zwei Reihen, zwei unterscheidbare Titel.
    @Test func theRailTitlesAreProvisionalAndDistinct() {
        let filme = HomeSectionLabel.title(for: .trendingMovies)
        let serien = HomeSectionLabel.title(for: .trendingSeries)
        #expect(filme != serien)
        #expect(!filme.contains("TheTVDB") && !serien.contains("TheTVDB"))
    }
}
