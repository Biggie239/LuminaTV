import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// **Der B-609-Fall, jetzt unter dem Umschwenk (B-612 PR 2).**
///
/// Die Zusage ist dieselbe geblieben: Ein unterbrochener Import darf kein Serien-Verzeichnis ohne
/// Episoden hinterlassen. Der Weg dorthin ist ein anderer. Früher löschte der Import zuerst und
/// baute am Ende neu auf; dazwischen lag ein Fenster, in dem eine Serienkarte ohne ihre Folgen
/// stand. Der Ausweg war, Verzeichnis und Ableitungsstempel VORHER zu entwerten — der fehlende
/// Stempel wirkte als persistiertes „Import unvollständig"-Signal für die Selbstheilung.
///
/// **Seit dem Umschwenk gibt es dieses Fenster nicht mehr**, und damit auch die Entwertung nicht:
/// Der neue Bestand entsteht unsichtbar daneben, ein Abbruch lässt den alten vollständig und in
/// sich stimmig stehen. Die Tests prüfen deshalb nicht mehr die Mechanik der Entwertung, sondern
/// die Zusage selbst — und zwar am **härteren** Ergebnis: Früher war der beste Ausgang ein
/// ehrlich geheilter Teilbestand, heute ist es der unversehrte Vollbestand von vorher.
@Suite struct SeriesDirectoryImportWindowTests {
    private func episode(
        _ streamID: String, series: String, seriesKey: String, season: Int, number: Int
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: "\(series) S0\(season)E0\(number)",
            logoURL: "http://logo/\(streamID).png",
            groupTitle: "Serien Top", kind: .series,
            normalizedStreamKey: "key-\(streamID)",
            seriesKey: seriesKey, seriesDisplayTitle: series,
            seasonNumber: season, episodeNumber: number
        )
    }

    private struct Abbruch: Error {}

    /// Ein Import, der mitten im Schreiben abbricht — über den Umschwenk-Seam, also auf dem echten
    /// Produktivpfad und nicht über einen nachgebauten Zustand.
    private func abgebrochenerImport(
        _ repo: ChannelCacheRepository, sourceID: UUID, teilbestand: [CachedChannelDTO]
    ) async throws {
        await #expect(throws: Abbruch.self) {
            try await repo.swapForTest(sourceID: sourceID, scopedKind: nil) { generation, context in
                for (offset, dto) in teilbestand.enumerated() {
                    context.insert(CachedChannel(
                        streamID: dto.streamID, name: dto.name, groupTitle: dto.groupTitle,
                        kind: .series, sourceID: sourceID,
                        normalizedStreamKey: dto.normalizedStreamKey, seriesKey: dto.seriesKey,
                        importOrder: offset, generation: generation
                    ))
                }
                try context.save()
                throw Abbruch()
            }
        }
    }

    /// **Der Kern.** Bricht der zweite Import mittendrin ab, steht danach die ALTE Serie
    /// vollständig da — nicht die halbe neue, und erst recht keine Karte ohne Folgen.
    @Test func abgebrochenerImportLaesstDenVorherigenSerienbestandUnversehrt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            episode("a1", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 1),
            episode("a2", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 2)
        ])

        try await abgebrochenerImport(repo, sourceID: sourceID, teilbestand: [
            episode("n1", series: "Neue Serie", seriesKey: "neue serie", season: 1, number: 1)
        ])

        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.map(\.displayTitle) == ["Alte Serie"])
        #expect(series.map(\.episodeCount) == [2])
        let episodes = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "alte serie", groupTitle: "Serien Top", seasonNumber: nil
        )
        #expect(episodes.map(\.streamID) == ["a1", "a2"])
    }

    /// Und es bleibt auch keine Geister-KATEGORIE übrig (ein früherer
    /// Zusatzbefund): Zähler und Bestand kippen gemeinsam, also passt der Zähler nach dem Abbruch
    /// weiterhin zum alten Bestand.
    @Test func abgebrochenerImportLaesstKeineGeisterkategorie() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            episode("a1", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 1),
            episode("a2", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 2)
        ])

        try await abgebrochenerImport(repo, sourceID: sourceID, teilbestand: [
            episode("n1", series: "Neue Serie", seriesKey: "neue serie", season: 1, number: 1),
            episode("n2", series: "Dritte Serie", seriesKey: "dritte serie", season: 1, number: 1)
        ])

        let groups = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(groups.map(\.groupTitle) == ["Serien Top"])
        // Eine Serie mit zwei Folgen → Zähler 1. Wären die abgebrochenen Zeilen sichtbar, stünde
        // hier 3.
        #expect(groups.map(\.channelCount) == [1])
    }

    /// **Die Stempel-Atomarität.** Der Ableitungsstempel liegt im selben `save()` wie die Marker.
    /// Ein abgebrochener Import darf ihn deshalb nicht erneuern — sonst hielte die Selbstheilung
    /// einen Bestand für frisch abgeleitet, den es gar nicht gibt.
    @Test func abgebrochenerImportErneuertDenAbleitungsstempelNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Bestand mit VERALTETEM Stempel — die Selbstheilung ist also fällig.
        let context = ModelContext(container)
        context.insert(CachedSeriesDerivation(
            sourceID: sourceID, version: SeriesGrouping.derivationVersion - 1
        ))
        try context.save()
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)

        try await abgebrochenerImport(repo, sourceID: sourceID, teilbestand: [
            episode("n1", series: "Neue Serie", seriesKey: "neue serie", season: 1, number: 1)
        ])

        #expect(
            try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true,
            "ein abgebrochener Import darf den Bestand nicht als frisch abgeleitet ausgeben"
        )
    }

    /// **Der Import-Vertrag hat sich umgekehrt — und das ist der Sinn von B-612 PR 3.**
    ///
    /// Die Regel: Eine abgebrochene Import-Stufe muss ihren vorherigen Cache
    /// behalten. Ein damals eingebauter Abbruchpunkt mitten im Schreiben verletzte das, weil der
    /// alte Bestand zu diesem Zeitpunkt schon gelöscht war — „Abbrechen" hätte einen vollständigen
    /// Katalog durch einen Teilbestand ersetzt. Die Antwort war, den Schreiblauf kooperativ zu Ende
    /// laufen zu lassen: Der Nutzer bekam den NEUEN Katalog, obwohl er abgebrochen hatte.
    ///
    /// **Die Zusage war nie „der Lauf schreibt zu Ende", sondern „der Nutzer bekommt keinen
    /// Teilbestand".** Seit der Umschwenk den neuen Bestand daneben aufbaut, wird sie besser
    /// erfüllt, indem der Lauf *aufhört*: Der bisherige Katalog bleibt unversehrt stehen, und
    /// „Abbrechen" heißt endlich abbrechen.
    ///
    /// Deterministisch ohne Timing: Der Abbruch kommt aus dem Fortschritts-Callback, der
    /// ausschließlich INNERHALB des Schreiblaufs feuert. Mit `batchSize: 1` fällt er auf den
    /// ersten geschriebenen Eintrag.
    @Test func cancelDuringChannelWriteKeepsThePreviousCatalogueIntact() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Test-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        // Erst ein vollständiger Import — das ist der Bestand, der den Abbruch überleben muss.
        try await cache.replaceChannels(sourceID: source.id, [
            episode("alt1", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 1),
            episode("alt2", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 2)
        ])

        let playlist = """
        #EXTM3U
        #EXTINF:-1 group-title="Serien Top",Serie A S01E01
        http://host/series/1.mkv
        #EXTINF:-1 group-title="Serien Top",Serie A S01E02
        http://host/series/2.mkv
        #EXTINF:-1 group-title="Serien Top",Serie A S01E03
        http://host/series/3.mkv
        #EXTINF:-1 group-title="Serien Top",Serie A S01E04
        http://host/series/4.mkv
        """
        var importer = SourceImporter(
            transport: HTTPTransport { _ in Data(playlist.utf8) }, store: store, cache: cache
        )
        importer.batchSize = 1

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            _ = try await importer.import(source) { event in
                if case .stageProgress(.channels, _) = event { box.task?.cancel() }
            }
        }
        _ = try? await box.task?.value

        // Der VORHERIGE Katalog steht unversehrt — nicht der neue, und schon gar kein Teilbestand.
        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.map(\.streamID).sorted() == ["alt1", "alt2"])
        // Und das Serien-Verzeichnis passt weiterhin dazu.
        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: source.id) == false)
        let series = try await cache.series(sourceID: source.id, groupTitle: "Serien Top", limit: 10)
        #expect(series.map(\.displayTitle) == ["Alte Serie"])
        #expect(series.map(\.episodeCount) == [2])
    }

    /// Regression: Der vollständige Import bleibt unverändert — Verzeichnis aufgebaut, Stempel
    /// aktuell, kein Heal-Bedarf. Die Entwertung darf den Normalfall nicht verändern.
    @Test func completedImportStillBuildsDirectoryAndStamps() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            episode("a1", series: "Serie A", seriesKey: "serie a", season: 1, number: 1),
            episode("a2", series: "Serie A", seriesKey: "serie a", season: 1, number: 2),
            episode("b1", series: "Serie B", seriesKey: "serie b", season: 1, number: 1)
        ])

        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.map(\.displayTitle) == ["Serie A", "Serie B"])
        #expect(series.map(\.episodeCount) == [2, 1])
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == false)
    }

    /// **Bestands-Migration (B-609).** Geräte, die den Fehler schon erlitten haben, tragen den
    /// Widerspruch mit einem Stempel der VORHERIGEN Ableitungs-Version im Store. Der Fix allein
    /// erreicht sie nicht — er verhindert nur neue Fälle. Der Versionssprung auf 4 ist der Weg
    /// dorthin: Der erste Serien-Lesezugriff räumt die Geisterkarten einmalig weg.
    @Test func existingDamagedStoreHealsOnceAfterVersionBump() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Beschädigter Bestand von vor dem Fix: Verzeichnis-Karte ohne jede Episode, gestempelt
        // auf die zum Schadenszeitpunkt aktuelle Version.
        let context = ModelContext(container)
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "Serien Top", seriesKey: "geisterserie",
            displayTitle: "Geisterserie", logoURL: nil, episodeCount: 3, importOrder: 0
        ))
        context.insert(CachedSeriesDerivation(
            sourceID: sourceID, version: SeriesGrouping.derivationVersion - 1
        ))
        try context.save()

        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.isEmpty)
        // Danach ist Ruhe — ein zweiter Heil-Auftrag findet nichts mehr zu tun.
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == false)
    }

    /// Ein reiner Live-Replace darf das Serien-Verzeichnis WEDER entwerten NOCH neu bauen —
    /// sonst entwertete jeder Sender-Refresh grundlos den Serienbestand und löste einen
    /// vollen Re-Derive aus (Regel 7: unnötige Arbeit über große Bestände).
    @Test func kindScopedLiveReplaceLeavesSeriesDirectoryIntact() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            episode("a1", series: "Serie A", seriesKey: "serie a", season: 1, number: 1)
        ])

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(
                streamID: "l1", name: "Sender 1", logoURL: nil,
                groupTitle: "Nachrichten", kind: .live, normalizedStreamKey: "key-l1"
            )
        ])

        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == false)
        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.map(\.displayTitle) == ["Serie A"])
    }
}
