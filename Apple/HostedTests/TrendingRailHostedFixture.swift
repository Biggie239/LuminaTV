import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Gemeinsamer Aufbau der Hosted-Tests des `TrendingRailStore` (B-822 PR 7, B-826; seit B-902 PR 6 mit
/// TMDB-Wochenlisten): Speicher mit Attrappen-Transport, frischem Abrufbudget und eigenem Verzeichnis
/// je Test. **Sprache fest Deutsch** (Zugang und Store), damit das Ergebnis nicht am Testgerät hängt.
@MainActor enum TrendingRailHostedFixture {
    final class Zaehler: @unchecked Sendable {
        private let lock = NSLock()
        private var wert = 0
        func erhoehen() { lock.withLock { wert += 1 } }
        var stand: Int { lock.withLock { wert } }
    }

    /// Ein Schalter, den ein Test während des Laufs umlegt (Lese-Tor, Fehlerfall des Scans).
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var wert: Bool
        init(_ wert: Bool = false) { self.wert = wert }
        var value: Bool {
            get { lock.withLock { wert } }
            set { lock.withLock { wert = newValue } }
        }
    }

    struct Aufbau {
        let store: TrendingRailStore
        let fileStore: TrendingListFileStore
        let matchStore: TrendingMatchFileStore
        let container: ModelContainer
        let directory: URL
        let anfragen: Zaehler
    }

    /// Einhängepunkte des Stores (B-826). `nil` heißt: Produktionsweg. Das Lese-Tor ist im Test
    /// standardmäßig offen und die Inhaltssprache fest Deutsch.
    struct Seams {
        var isReadAllowed: () -> Bool = { true }
        var readDurableState: ((ModelContainer, UUID, ChannelKind) async throws -> CatalogDurableState)?
        var readStored: ((TrendingMatchFileStore, UUID) async -> TrendingMatchFile?)?
        var resolveCatalog: ((ModelContainer, TrendingWeekSnapshot, UUID) async throws -> TrendingRailStore.Matches)?
        /// B-827: hält den ersten Transportaufruf des Abrufs an, bis der Test ihn freigibt.
        var abrufGate: ScanGate?
        /// B-828: gestellte Uhr des Abrufs; `nil` heißt Systemuhr.
        var now: (() -> Date)?
    }

    /// Eine Seite der Wochenliste je Art: Film 7, Serie 8 (je eine Seite, also zwei Anfragen je Lauf).
    /// `unvollstaendig`: Die Filmliste meldet zwei Seiten, Seite 2 kommt leer (widersprüchlicher Stand).
    nonisolated static func listenJSON(url: URL, unvollstaendig: Bool = false) -> Data {
        let isSeries = url.path.contains("/tv/")
        if unvollstaendig, !isSeries, url.query?.contains("page=2") == true {
            return Data(#"{"page":2,"total_pages":2,"results":[]}"#.utf8)
        }
        let totalPages = unvollstaendig && !isSeries ? 2 : 1
        return Data(("""
        {"page":1,"total_pages":\(totalPages),"results":[{"id":\(isSeries ? 8 : 7),"\(isSeries ? "name" : "title")":"Test",
        "poster_path":"/p.jpg","release_date":"2026-01-01","first_air_date":"2026-01-01","vote_count":50,
        "vote_average":7.0}]}
        """).utf8)
    }

    /// Frischer Speicher je Test: Das Abrufbudget des Laders ist gerätelokal und würde sonst zwischen
    /// den Tests (und mit der App) geteilt.
    /// `nonisolated`, damit der Speicher als eigenständiger Wert an den Lader übergehen kann.
    nonisolated static func makeDefaults(suiteName: String) -> UserDefaults {
        UserDefaults(suiteName: suiteName) ?? UserDefaults()
    }

    static func freshDefaults() throws -> String {
        let name = "TrendingRailStoreHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return name
    }

    static func aufbau(
        token: Bool = true, status: Int = 200, netzFehler: Bool = false, defaults suiteName: String? = nil,
        zweiteAnfrageKaputt: Bool = false, unvollstaendig: Bool = false, seams: Seams = Seams(),
        container reused: ModelContainer? = nil, directory reusedDirectory: URL? = nil
    ) throws -> Aufbau {
        let container = try reused ?? ModelContainerFactory.makeInMemoryContainer()
        let directory = reusedDirectory ?? FileManager.default.temporaryDirectory
            .appending(path: "popular-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        let matchStore = TrendingMatchFileStore(directoryURL: directory.appending(path: "Matches"))
        let fileStore = TrendingListFileStore(directoryURL: directory)
        let anfragen = Zaehler()
        let abrufGate = seams.abrufGate
        let transport = TMDBTransport { url in
            anfragen.erhoehen()
            if anfragen.stand == 1 { await abrufGate?.hold() }
            if netzFehler { throw URLError(.notConnectedToInternet) }
            if zweiteAnfrageKaputt, anfragen.stand == 2 { return TMDBTransport.Response(statusCode: 500, data: Data()) }
            return TMDBTransport.Response(statusCode: status, data: Self.listenJSON(url: url, unvollstaendig: unvollstaendig))
        }
        let speicher = try Self.makeDefaults(suiteName: suiteName ?? Self.freshDefaults())
        let loader = TMDBTrendingListLoader(makeAccess: {
            token ? TMDBAccess(
                key: ResolvedTMDBKey(apiKey: "test-key", fingerprint: "fp"), transport: transport,
                gate: TMDBRequestGate(minimumSpacing: .zero), language: .german
            ) : nil
        }, defaults: speicher)
        let store = TrendingRailStore(
            container: container, fileStore: fileStore, loader: loader, matchStore: matchStore,
            isReadAllowed: seams.isReadAllowed,
            contentLanguage: { .german },
            readDurableState: seams.readDurableState ?? {
                try await CatalogDurableStateReader.read(modelContainer: $0, sourceID: $1, kind: $2)
            },
            readStored: seams.readStored ?? TrendingRailStore.storedMatchFile,
            resolveCatalog: seams.resolveCatalog ?? TrendingRailStore.scanCatalog,
            now: seams.now ?? { Date() }
        )
        return Aufbau(
            store: store, fileStore: fileStore, matchStore: matchStore, container: container,
            directory: directory, anfragen: anfragen
        )
    }

    static func gueltigeListe(fetchedAt: Date = Date()) -> TrendingWeekSnapshot {
        TrendingWeekSnapshot(
            // Ganze Sekunden: ISO-8601 kodiert ohne Bruchteile, sonst wäre der Rückweg nie gleich.
            fetchedAt: Date(timeIntervalSince1970: fetchedAt.timeIntervalSince1970.rounded(.down)),
            contentLanguage: MetadataContentLanguage.german.rawValue,
            movies: [TrendingEntry(
                id: 1, title: "Alt", originalTitle: nil, posterPath: "https://image.tmdb.org/t/p/w500/p.jpg",
                backdropPath: nil, plot: nil, year: 2025, rating: nil
            )],
            series: []
        )
    }

    /// Ein Speicher **ohne Lese-Tor** und ohne Zugang, mit eigenen Verzeichnissen: Er liest nie die echten
    /// Dateien des Geräts und ruft nie ab. Für Tests anderer Speicher (Katalog-Kopf), die nur eine
    /// leere Trend-Quelle brauchen.
    static func leererStore(container: ModelContainer) -> TrendingRailStore {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "popular-store-leer-\(UUID().uuidString)", directoryHint: .isDirectory)
        return TrendingRailStore(
            container: container, fileStore: TrendingListFileStore(directoryURL: directory),
            loader: TMDBTrendingListLoader(makeAccess: { nil }, defaults: makeDefaults(suiteName: "leer-\(UUID().uuidString)")),
            matchStore: TrendingMatchFileStore(directoryURL: directory.appending(path: "Matches")),
            isReadAllowed: { false }, contentLanguage: { .german }
        )
    }

    /// Wartet, bis der Hintergrundabruf durch ist (eigener Task im Store).
    static func warteAufAbruf(_ store: TrendingRailStore, revision: Int) async throws {
        for _ in 0..<100 where store.revision == revision {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
