import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// `TrendingListFileStore` (B-780): Hin- und Rückweg, Anzeigegrenze nach 28 Tagen (B-826), andere Sprache
/// ist ungültig, fehlende Datei liefert `nil`. Ein `fetchedAt` in
/// der Zukunft ist ebenfalls ungültig, nicht unbegrenzt gültig.
@Suite("TrendingListFileStore")
struct TrendingListFileStoreTests {
    private func makeStore() throws -> (store: TrendingListFileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("trending-list-tests-\(UUID().uuidString)", isDirectory: true)
        return (TrendingListFileStore(directoryURL: directory), directory)
    }

    private func makeSnapshot(fetchedAt: Date, contentLanguage: String = "de-DE") -> TrendingWeekSnapshot {
        // Auf ganze Sekunden abgeschnitten: ISO-8601 kodiert ohne Sekundenbruchteile (Muster
        // `TopShelfStageFile.generatedAt`) — ohne das Abschneiden wäre ein frisch gebauter Wert
        // nach dem Rückweg nie exakt gleich dem gelesenen.
        let truncated = Date(timeIntervalSince1970: fetchedAt.timeIntervalSince1970.rounded(.down))
        return TrendingWeekSnapshot(
            fetchedAt: truncated, contentLanguage: contentLanguage,
            movies: [TrendingEntry(
                id: 1, title: "Testfilm", originalTitle: "Test Movie", posterPath: "p",
                backdropPath: "b", plot: "Handlung", year: 2020, rating: "7.5"
            )],
            series: []
        )
    }

    @Test func hinUndRueckwegLiefertDenselbenInhalt() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = makeSnapshot(fetchedAt: Date())

        try await store.write(snapshot)
        let read = await store.read(contentLanguage: "de-DE")

        #expect(read == snapshot)
    }

    @Test func fehlendeDateiLiefertNil() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(await store.read(contentLanguage: "de-DE") == nil)
    }

    /// B-826, E1: Eine abgelaufene (7 Tage), aber anzeigbare Liste wird weiter gelesen.
    @Test func achtTageAlteDateiBleibtLesbar() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        try await store.write(makeSnapshot(fetchedAt: now.addingTimeInterval(-8 * 24 * 60 * 60)))

        #expect(await store.read(contentLanguage: "de-DE", now: now) != nil)
    }

    @Test func neunundzwanzigTageAlteDateiLiefertNil() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        try await store.write(makeSnapshot(fetchedAt: now.addingTimeInterval(-29 * 24 * 60 * 60)))

        #expect(await store.read(contentLanguage: "de-DE", now: now) == nil)
    }

    @Test func nochGueltigeDateiInnerhalbVonSiebenTagenBleibtLesbar() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        try await store.write(makeSnapshot(fetchedAt: now.addingTimeInterval(-6 * 24 * 60 * 60)))

        #expect(await store.read(contentLanguage: "de-DE", now: now) != nil)
    }

    @Test func andereSpracheGiltAlsUngueltig() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.write(makeSnapshot(fetchedAt: Date(), contentLanguage: "de-DE"))

        #expect(await store.read(contentLanguage: "en-US") == nil)
    }

    /// Vor dem Fix bestand `now.timeIntervalSince(fetchedAt) <= maxAge`
    /// auch für eine negative Differenz (Zukunft), die Liste wäre damit unbegrenzt gültig geblieben.
    @Test func zukuenftigerZeitstempelGiltAlsUngueltig() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        try await store.write(makeSnapshot(fetchedAt: now.addingTimeInterval(60 * 60)))

        #expect(await store.read(contentLanguage: "de-DE", now: now) == nil)
    }

    // MARK: - Versionierung und Löschen der Alt-Dateien (B-822 PR 5a-1, B-902 PR 6)

    private func writeLegacyFile(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = directory.appending(path: TrendingListFileStore.legacyFileName)
        try Self.legacyTMDBFile.write(to: legacy)
        return legacy
    }

    /// Eine gültig aussehende Datei der TMDB-Wochenliste (alte Form mit `tmdbID`).
    private static var legacyTMDBFile: Data {
        let fetchedAt = ISO8601DateFormatter().string(from: Date())
        return Data("""
        {"fetchedAt":"\(fetchedAt)","contentLanguage":"de-DE","series":[],
         "movies":[{"tmdbID":1,"title":"Alt","posterPath":"https://image.tmdb.org/p.jpg"}]}
        """.utf8)
    }

    @Test func dieNeueDateiHeisstAnders() {
        #expect(TrendingListFileStore.fileName == "trending-tmdb-v1.json")
        #expect(TrendingListFileStore.fileName != TrendingListFileStore.legacyFileName)
        #expect(TrendingListFileStore.fileName != TrendingListFileStore.legacyTVDBFileName)
        #expect(TrendingListFileStore.legacyTVDBFileName == "popular-tvdb-v1.json")
    }

    /// Eine gültig aussehende Datei der TheTVDB-Beliebtheitsliste (Marker `tvdb-popular`).
    private func writeLegacyTVDBFile(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = directory.appending(path: TrendingListFileStore.legacyTVDBFileName)
        let fetchedAt = ISO8601DateFormatter().string(from: Date())
        try Data("""
        {"fetchedAt":"\(fetchedAt)","contentLanguage":"tvdb-popular","series":[],
         "movies":[{"id":7,"title":"Alt","aliases":[],"posterPath":"https://artworks.thetvdb.com/p.jpg"}]}
        """.utf8).write(to: legacy)
        return legacy
    }

    @Test func eineAlteTheTVDBDateiWirdNieGelesenUndBeimStartGeloescht() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = try writeLegacyTVDBFile(in: directory)

        #expect(await store.read(contentLanguage: "de-DE") == nil)
        #expect(await store.read(contentLanguage: "tvdb-popular") == nil)

        await store.removeLegacyLists()
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func beideAltDateienGehenInEinemLaufUndDieNeueBleibt() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tmdb = try writeLegacyFile(in: directory)
        let tvdb = try writeLegacyTVDBFile(in: directory)
        let snapshot = makeSnapshot(fetchedAt: Date())
        try await store.write(snapshot)

        await store.removeLegacyLists()

        #expect(!FileManager.default.fileExists(atPath: tmdb.path))
        #expect(!FileManager.default.fileExists(atPath: tvdb.path))
        #expect(await store.read(contentLanguage: "de-DE") == snapshot, "die neue Datei bleibt")
    }

    @Test func eineAlteTmdbDateiWirdNieGelesen() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try writeLegacyFile(in: directory)

        #expect(await store.read(contentLanguage: "de-DE") == nil)
        #expect(await store.read(contentLanguage: "tvdb-popular") == nil)
    }

    @Test func removeLegacyListsLoeschtNurDieAltenDateien() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = try writeLegacyFile(in: directory)
        let snapshot = makeSnapshot(fetchedAt: Date())
        try await store.write(snapshot)

        await store.removeLegacyLists()

        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(await store.read(contentLanguage: "de-DE") == snapshot, "die neue Datei bleibt")
    }

    @Test func removeLegacyListsIstWiederholbarUndOhneDateiHarmlos() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.removeLegacyLists()
        _ = try writeLegacyFile(in: directory)
        await store.removeLegacyLists()
        await store.removeLegacyLists()

        #expect(!FileManager.default.fileExists(
            atPath: directory.appending(path: TrendingListFileStore.legacyFileName).path
        ))
    }

    @Test func removeLegacyListsLaesstNachbardateienUndVerzeichnisStehen() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try writeLegacyFile(in: directory)
        let nachbar = directory.appending(path: "nachbar.json")
        try Data("x".utf8).write(to: nachbar)

        await store.removeLegacyLists()

        #expect(FileManager.default.fileExists(atPath: nachbar.path))
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }

    // MARK: - B-827: Sperren an der Schreibgrenze

    @Test func schreibenLaeuftNichtWaehrendEinesResets() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = ActivityQuiesce()
        gate.engage()

        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                try await store.write(makeSnapshot(fetchedAt: Date()))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path), "kein Ordner, keine Datei")
    }

    @Test func einTicketVorDemResetWirdAbgelehntAuchNachDerFreigabe() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()

        await store.invalidateTickets()

        await #expect(throws: TrendingListTicketRevoked.self) {
            try await store.write(makeSnapshot(fetchedAt: Date()), ticket: ticket)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func einFrischesTicketSchreibt() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = makeSnapshot(fetchedAt: Date())
        await store.invalidateTickets()
        let ticket = await store.currentTicket()

        try await store.write(snapshot, ticket: ticket)

        #expect(await store.read(contentLanguage: "de-DE") == snapshot)
    }
}
