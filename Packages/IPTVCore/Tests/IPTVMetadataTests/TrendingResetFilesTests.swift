import Foundation
import Testing
@testable import IPTVSync
@testable import IPTVMetadata

/// B-902 PR 6, Reset-Verteilung (Plan 6.2): Die Trendliste ist **global** (nur der volle Reset löscht
/// sie), der Abgleich liegt **je Quelle** im Katalog-Ordner (volle Löschung **und** Aufräum-Weg der
/// Fernlöschung). Die Wurzeln bilden `AppResetController` (`roots`, `catalogResetRoots`) aus denselben
/// Ordnern; hier stehen die echten Dateien der Speicher unter denselben Rollen.
@Suite("Trend-Dateien · Reset-Verteilung")
struct TrendingResetFilesTests {
    private struct Aufbau {
        let base: URL
        let list: TrendingListFileStore
        let matches: TrendingMatchFileStore
        let listFile: URL
        let matchFile: URL
    }

    private func makeAufbau() async throws -> Aufbau {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "trending-reset-\(UUID().uuidString)", directoryHint: .isDirectory)
        let list = TrendingListFileStore(directoryURL: base.appending(path: "TrendingList", directoryHint: .isDirectory))
        let matches = TrendingMatchFileStore(
            directoryURL: base.appending(path: "TrendingMatches", directoryHint: .isDirectory)
        )
        let snapshot = TrendingWeekSnapshot(
            fetchedAt: Date(timeIntervalSince1970: 1_792_000_000), contentLanguage: "de-DE",
            movies: [TrendingEntry(
                id: 1, title: "Film", originalTitle: nil, posterPath: "https://image.tmdb.org/t/p/w500/a.jpg",
                backdropPath: nil, plot: nil, year: 2026, rating: nil
            )],
            series: []
        )
        try await list.write(snapshot)
        let key = TrendingMatchTestSupport.key()
        try await matches.write(record: TrendingMatchTestSupport.record(), key: key)
        return Aufbau(
            base: base, list: list, matches: matches,
            listFile: list.directoryURL.appending(path: TrendingListFileStore.fileName),
            matchFile: matches.directoryURL.appending(path: "trending-matches-v3-\(key.sourceID.uuidString).json")
        )
    }

    private func cleaner(_ aufbau: Aufbau) throws -> DirectoryTreeReset {
        let marker = aufbau.base.appending(path: "marker/state.json")
        return try DirectoryTreeReset(
            roots: [aufbau.matches.directoryURL, aufbau.list.directoryURL],
            catalogRoots: [aufbau.matches.directoryURL], protectedURLs: [marker]
        )
    }

    @Test func derVolleResetLoeschtListeUndAbgleich() async throws {
        let aufbau = try await makeAufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.base) }
        #expect(FileManager.default.fileExists(atPath: aufbau.listFile.path))
        #expect(FileManager.default.fileExists(atPath: aufbau.matchFile.path))

        let cleaner = try cleaner(aufbau)
        try cleaner.removeResetFiles()

        #expect(!FileManager.default.fileExists(atPath: aufbau.listFile.path))
        #expect(!FileManager.default.fileExists(atPath: aufbau.matchFile.path))
        #expect(cleaner.remainingCount() == 0)
    }

    @Test func derAufraeumWegDerFernloeschungRaeumtDenAbgleichNichtAberDieGlobaleListe() async throws {
        let aufbau = try await makeAufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.base) }

        try cleaner(aufbau).removeCatalogFiles()

        #expect(!FileManager.default.fileExists(atPath: aufbau.matchFile.path), "Abgleich ist Kataloginhalt einer Quelle")
        #expect(FileManager.default.fileExists(atPath: aufbau.listFile.path), "die Liste ist nicht quellenbezogen")
    }

    /// Nach einem Reset ist die Liste weg und wird nie aus einer Alt-Datei wiederhergestellt.
    @Test func nachDemResetLiestDerSpeicherKeineListe() async throws {
        let aufbau = try await makeAufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.base) }

        try cleaner(aufbau).removeResetFiles()

        #expect(await aufbau.list.read(contentLanguage: "de-DE", now: Date(timeIntervalSince1970: 1_792_000_100)) == nil)
    }
}
