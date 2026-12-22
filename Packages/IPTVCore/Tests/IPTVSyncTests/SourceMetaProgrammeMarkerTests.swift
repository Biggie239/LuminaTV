import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-938: Kein Weg außer einem erfolgreichen Programm-Umschwenk oder dem
/// ausdrücklichen Leer- bzw. Räumpfad ändert, welche Programmgeneration (oder ob der Altpool) für eine
/// Playlist gelesen wird.
///
/// **B-939 (Nutzerentscheid „der Leser folgt der Heilung"):** Der Leser nimmt dieselbe Zeile wie die
/// Zusammenführung — die jüngste MIT Marker (`SourceMetaSelection`). Die Ausgangslage dieser Suite
/// (jüngste Zeile ohne Marker, ältere mit Marker G) zeigt deshalb von Anfang an G statt des Altpools;
/// die Invariante selbst, „kein Meta-Schreiber ändert, was gelesen wird", gilt unverändert.
@Suite struct SourceMetaProgrammeMarkerTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private let older = Date(timeIntervalSince1970: 1_000)
    private let newer = Date(timeIntervalSince1970: 2_000)

    /// Jeder speichernde Meta-Weg, der die Zusammenführung berührt (Aufzählung siehe Backlog B-938).
    enum Path: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case xtreamLogin, registerCatalog, markRefreshed, originWriter, catalogSwap
        case titleKeyReheal, clearOrigin

        var testDescription: String { rawValue }
    }

    private struct Setup {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let p: UUID
        let marker: UUID
    }

    /// P hat zwei Meta-Zeilen: die jüngere ohne Marker, die ältere mit Marker G. Der Leser nimmt die
    /// Zeile mit Marker und liest G („Neu"); der Altpool („Alt") bleibt ungelesen.
    private func setUp(
        newerAt: Date? = nil, olderMarker: UUID?? = nil, newerMarker: UUID? = nil, kind: SourceKind = .m3uURL
    ) throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let p = UUID()
        let marker = UUID()
        try seedSource(sourceID: p, kind: kind, in: container)
        let context = ModelContext(container)
        let olderRow = CachedSourceMeta(
            sourceID: p, lastRefreshedAt: older, activeProgrammeGeneration: olderMarker ?? marker
        )
        olderRow.epgOriginRaw = "custom"
        olderRow.lastProgrammeRefreshAt = Date(timeIntervalSince1970: 1_500)
        context.insert(olderRow)
        context.insert(CachedSourceMeta(
            sourceID: p, lastRefreshedAt: newerAt ?? newer, activeProgrammeGeneration: newerMarker
        ))
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Alt", start: start, stop: start.addingTimeInterval(900), sourceID: nil
        ))
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Neu", start: start, stop: start.addingTimeInterval(900),
            sourceID: p, generation: marker
        ))
        try context.save()
        return Setup(
            container: container, cache: ChannelCacheRepository.make(modelContainer: container),
            p: p, marker: marker
        )
    }

    private func nowTitle(_ s: Setup) async throws -> String? {
        try await ProgrammeStore(modelContainer: s.container)
            .nowNext(tvgID: "tvg-1", sourceID: s.p, at: start.addingTimeInterval(300)).now?.title
    }

    private func metaRows(_ s: Setup) throws -> [CachedSourceMeta] {
        let p = s.p
        return try ModelContext(s.container).fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == p }, sortBy: [SortDescriptor(\.lastRefreshedAt, order: .reverse)]
        ))
    }

    private func orphanCount(_ s: Setup) throws -> Int {
        let marker = s.marker
        return try ModelContext(s.container).fetchCount(FetchDescriptor<CachedProgramme>(
            predicate: #Predicate { $0.generation == marker }
        ))
    }

    /// Führt den Weg aus. Fehler des Weges selbst sind nicht Gegenstand; der Zustand danach ist es.
    private func run(_ path: Path, _ s: Setup) async throws {
        switch path {
        case .xtreamLogin:
            try await s.cache.storeConnectionLimit(
                sourceID: s.p, accountDigest: "digest", maxConnections: 1,
                subscription: ProviderSubscription(expiresAt: nil, isTrial: false), serverTimeZone: .set("Europe/Berlin")
            )
        case .registerCatalog:
            try await s.cache.registerSourceForCacheCleanup(sourceID: s.p)
        case .markRefreshed:
            try await s.cache.markRefreshed(sourceID: s.p, at: Date(timeIntervalSince1970: 3_000))
        case .originWriter:
            try await s.cache.setEPGOrigin("header", sourceID: s.p)
        case .clearOrigin:
            try await s.cache.setEPGOrigin(nil, sourceID: s.p)
        case .catalogSwap:
            try await s.cache.replaceChannels(sourceID: s.p, kind: .live, [])
        case .titleKeyReheal:
            try await s.cache.rehealTitleKeysIfNeeded(sourceID: s.p)
        }
    }

    // MARK: - Der Kernfall

    @Test(arguments: Path.allCases)
    func noMetaWriterChangesWhatThePlaylistReads(path: Path) async throws {
        let s = try setUp(kind: path == .titleKeyReheal ? .xtream : .m3uURL)
        if path == .titleKeyReheal {
            let context = ModelContext(s.container)
            context.insert(CachedSeriesDerivation(sourceID: s.p, version: SeriesGrouping.derivationVersion))
            for index in 0..<3 {
                context.insert(CachedChannel(
                    streamID: "\(index)", name: "Titel \(index) (2020)", groupTitle: "G", kind: .vod,
                    sourceID: s.p, importOrder: index, generation: nil
                ))
            }
            try context.save()
        }
        // Ausgangslage belegt: Der Leser zeigt die Generation der Marker-Zeile.
        #expect(try await nowTitle(s) == "Neu")
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker)

        try await run(path, s)

        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker,
                "die Markerauswahl bleibt")
        #expect(try await nowTitle(s) == "Neu", "gelesen wird weiter dieselbe Generation")
        // Nicht jeder Weg führt zusammen (Registrierung): Der Marker steht nach dem Weg auf genau einer Zeile.
        #expect(try metaRows(s).compactMap(\.activeProgrammeGeneration) == [s.marker])
    }

    /// Die Herkunft beschreibt den sichtbaren Stand: Sie wandert zusammen mit dem Marker aus der
    /// gewählten (älteren) Zeile auf die Überlebende — „Eigene Adresse" steht über G, nicht über etwas
    /// anderem (B-939; vorher blieben beide an der jüngsten Zeile ohne Marker).
    @Test func originAndProgrammeStampTravelWithTheMarkerRow() async throws {
        let s = try setUp()
        try await s.cache.markRefreshed(sourceID: s.p, at: Date(timeIntervalSince1970: 3_000))

        let rows = try metaRows(s)
        #expect(rows.count == 1)
        #expect(rows.first?.activeProgrammeGeneration == s.marker)
        #expect(rows.first?.epgOriginRaw == "custom")
        #expect(rows.first?.lastProgrammeRefreshAt == Date(timeIntervalSince1970: 1_500))
    }

    // MARK: - Konto-Leser

    @Test func accountReadersNeitherMergeNorDeleteNorLeaveChanges() async throws {
        let s = try setUp()
        let before = try metaRows(s).count
        #expect(before == 2)

        _ = try await s.cache.storedConnectionLimit(sourceID: s.p)
        _ = try await s.cache.storedSubscription(sourceID: s.p)
        _ = try await s.cache.storedServerTimeZoneID(sourceID: s.p)

        #expect(await s.cache.hasUnsavedChangesForTest() == false)
        #expect(try metaRows(s).count == before, "keine Zeile gelöscht")
        #expect(try await nowTitle(s) == "Neu")
        // Ein fremder Speichervorgang auf demselben Kontext darf nichts mehr festschreiben.
        try await s.cache.registerSourceForCacheCleanup(sourceID: s.p)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker)
    }

    @Test func accountReadersReadTheNewestRow() async throws {
        let s = try setUp()
        let context = ModelContext(s.container)
        let rows = try context.fetch(FetchDescriptor<CachedSourceMeta>())
        for row in rows {
            row.accountDigest = row.activeProgrammeGeneration == nil ? "neu" : "alt"
            row.serverTimeZoneID = row.activeProgrammeGeneration == nil ? "Europe/Berlin" : "UTC"
        }
        try context.save()

        #expect(try await s.cache.storedConnectionLimit(sourceID: s.p)?.accountDigest == "neu")
        #expect(try await s.cache.storedServerTimeZoneID(sourceID: s.p) == "Europe/Berlin")
    }

    // MARK: - Xtream-Anmeldung, danach Abbruch im Katalog

    @Test func xtreamLoginFollowedByACatalogFailureKeepsTheLegacyPool() async throws {
        let s = try setUp(kind: .xtream)
        try await s.cache.storeConnectionLimit(
            sourceID: s.p, accountDigest: "digest", maxConnections: 2, serverTimeZone: .set("Europe/Berlin")
        )
        #expect(try await nowTitle(s) == "Neu", "schon direkt nach der Anmeldung")

        // Der Import bricht danach ab: ein abgebrochener Katalog-Umschwenk.
        let failing = Task { try await s.cache.replaceChannels(sourceID: s.p, kind: .live, []) }
        failing.cancel()
        _ = try? await failing.value

        #expect(try await nowTitle(s) == "Neu")
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker)
        #expect(try await s.cache.storedConnectionLimit(sourceID: s.p)?.maxConnections == 2)
    }

    // MARK: - Gegenprobe: der erfolgreiche Umschwenk

    @Test func aSuccessfulProgrammeSwapStillHealsDuplicatesAndSetsTheNewMarker() async throws {
        let s = try setUp()
        let dto = CachedProgrammeDTO(
            channelTvgID: "tvg-1", title: "Frisch", start: start, stop: start.addingTimeInterval(900)
        )

        try await s.cache.replaceProgrammes(sourceID: s.p, [dto], epgOrigin: .set("header"))

        let rows = try metaRows(s)
        #expect(rows.count == 1, "Duplikate beim Umschwenk zusammengeführt")
        let marker = try #require(rows.first?.activeProgrammeGeneration)
        #expect(marker != s.marker)
        #expect(rows.first?.epgOriginRaw == "header")
        #expect(try await nowTitle(s) == "Frisch")
        #expect(try orphanCount(s) == 0, "die verwaiste Generation G wurde vom Nachlauf geräumt")
    }

    // MARK: - Verwaiste Generationen

    /// Eine verlorene Generation entsteht, wenn zwei Zeilen verschiedene Marker nennen: Der Leser
    /// nimmt die jüngere, die Zusammenführung räumt die andere weg. Deren Sendungen sind unsichtbar und
    /// werden vom nächsten Umschwenk geräumt.
    @Test func anOrphanedGenerationIsInvisibleAndReclaimedByTheNextSwap() async throws {
        let winner = UUID()
        let s = try setUp(newerMarker: winner)
        let context = ModelContext(s.container)
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Neu2", start: start, stop: start.addingTimeInterval(900),
            sourceID: s.p, generation: winner
        ))
        try context.save()
        try await s.cache.storeConnectionLimit(sourceID: s.p, accountDigest: "d", maxConnections: 1)

        #expect(try metaRows(s).count == 1, "die Anmeldung hat zusammengeführt")
        #expect(try await nowTitle(s) == "Neu2", "die jüngere Marker-Zeile gewinnt")
        #expect(try orphanCount(s) == 1, "die Sendungen der verworfenen Generation bleiben vorerst liegen")

        let dto = CachedProgrammeDTO(
            channelTvgID: "tvg-1", title: "Frisch", start: start, stop: start.addingTimeInterval(900)
        )
        try await s.cache.replaceProgrammes(sourceID: s.p, [dto])
        #expect(try orphanCount(s) == 0)
    }

    // MARK: - Gleichstand

    /// B-939 (vorher: „eine mehrdeutige Auswahl bleibt mehrdeutig"): Bei Gleichstand mit einem
    /// Marker auf nur einer Zeile ist die Wahl eindeutig; jeder Schreiber führt zusammen und der
    /// Leser sieht davor und danach dasselbe.
    @Test(arguments: [Path.xtreamLogin, .registerCatalog, .markRefreshed, .originWriter, .clearOrigin])
    func aTieWithOneMarkerRowKeepsTheMarkerForEveryWriter(path: Path) async throws {
        let s = try setUp(newerAt: older)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker)

        try await run(path, s)

        #expect(try metaRows(s).compactMap(\.activeProgrammeGeneration) == [s.marker])
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker)
        #expect(try await nowTitle(s) == "Neu")
    }

    /// Eine strikt ältere Zeile mit anderem Marker zählt nicht: gewählt wird die jüngste Marker-Zeile.
    @Test func aStrictlyOlderRowWithAnotherMarkerDoesNotCount() async throws {
        let s = try setUp(newerAt: older)
        let context = ModelContext(s.container)
        context.insert(CachedSourceMeta(
            sourceID: s.p, lastRefreshedAt: Date(timeIntervalSince1970: 100), activeProgrammeGeneration: UUID()
        ))
        try context.save()

        try await s.cache.storeConnectionLimit(sourceID: s.p, accountDigest: "d", maxConnections: 1)

        #expect(try metaRows(s).count == 1)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.marker)
    }

    // MARK: - Status als Einheit

    /// Der Abrufstatus gehört zur gewählten Zeile (B-939) und wandert mit dem Marker **als Einheit**:
    /// Versuchszeit, Kennung und Fehlerwort der Marker-Zeile, nie je Feld gemischt mit einer anderen.
    @Test func theAttemptStatusTravelsWithTheMarkerRowAsOneUnit() async throws {
        let s = try setUp()
        let context = ModelContext(s.container)
        let rows = try context.fetch(FetchDescriptor<CachedSourceMeta>(sortBy: [SortDescriptor(\.lastRefreshedAt)]))
        // Ältere Zeile (mit Marker): Versuch mit Fehlerwort. Jüngste Zeile: ein jüngerer Versuch ohne Wort.
        let markerAttemptID = UUID()
        rows[0].lastProgrammeAttemptAt = Date(timeIntervalSince1970: 10)
        rows[0].lastProgrammeAttemptID = markerAttemptID
        rows[0].lastProgrammeFailureRaw = "unreachable"
        rows[1].lastProgrammeAttemptAt = Date(timeIntervalSince1970: 20)
        rows[1].lastProgrammeAttemptID = UUID()
        try context.save()

        try await s.cache.markRefreshed(sourceID: s.p)

        let survivor = try #require(try metaRows(s).first)
        #expect(survivor.lastProgrammeAttemptAt == Date(timeIntervalSince1970: 10))
        #expect(survivor.lastProgrammeAttemptID == markerAttemptID)
        #expect(survivor.lastProgrammeFailureRaw == "unreachable", "der Status der gewählten Zeile, als Einheit")
    }
}
