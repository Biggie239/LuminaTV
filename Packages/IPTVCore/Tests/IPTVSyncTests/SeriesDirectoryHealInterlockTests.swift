import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-609: Der Import und die Serien-Heilung dürfen sich nicht in die Quere
/// kommen.
///
/// Der Import entwertet seit B-609 den Ableitungs-Stempel, bevor er löscht — genau dieses Fehlen
/// ist das Signal „unvollständig". Damit gilt die Quelle für die Dauer des Imports als
/// heilbedürftig, und der `SeriesDirectoryHealCoordinator` heilt auf einem EIGENEN Aktor mit
/// eigenem `ModelContext` auf demselben Store. Öffnet jemand während eines langen Imports den
/// Serien-Tab, läuft ein Heal über den halb geschriebenen Bestand und stempelt ihn am Ende als
/// gültig. Scheitert der Import danach, ist der Teilbestand dauerhaft „gültig" gestempelt — genau
/// der Schaden, den B-609 beseitigt.
@Suite struct SeriesDirectoryHealInterlockTests {
    /// Bestand, der eine Heilung auslöst: M3U-Serienkanäle, kein Verzeichnis, kein Stempel.
    private func seedHealableStock(container: ModelContainer, sourceID: UUID) throws {
        let context = ModelContext(container)
        for (offset, streamID) in ["e1", "e2"].enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: "Serie A S01E0\(offset + 1)", logoURL: nil,
                groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
                normalizedStreamKey: "key-\(streamID)", importOrder: offset
            ))
        }
        try context.save()
    }

    private func seriesRowCount(container: ModelContainer, sourceID: UUID) throws -> Int {
        let context = ModelContext(container)
        return try context.fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )).count
    }

    /// Kern der Sperre: Im offenen Import-Fenster heilt und stempelt niemand.
    @Test func healIsSuppressedWhileImportWindowIsOpen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedHealableStock(container: container, sourceID: sourceID)
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)

        let coordinator = SeriesDirectoryHealCoordinator()
        await coordinator.beginImport(sourceID: sourceID)
        await coordinator.ensureHealed(container: container, sourceID: sourceID)

        // Nichts gebaut, nichts gestempelt — der Import baut das Verzeichnis am Ende selbst.
        #expect(try seriesRowCount(container: container, sourceID: sourceID) == 0)
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)

        // Nach dem Schließen greift die Heilung wieder.
        await coordinator.endImport(sourceID: sourceID)
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        #expect(try seriesRowCount(container: container, sourceID: sourceID) == 1)
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == false)
    }

    /// Die Sperre gilt nur für die betroffene Quelle — ein Import darf die Heilung anderer
    /// Quellen nicht mit blockieren.
    @Test func importWindowOnlyBlocksItsOwnSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let importing = UUID()
        let other = UUID()
        // Beide Quellen brauchen ihre `Source`-Zeile (B-639): Seit PR #257 lehnt der Heilpfad eine
        // Quelle ohne sie ab (`requireSourceRow`) — verwaiste Caches werden eingesammelt, nicht
        // geheilt. Ohne diese Zeilen prüfte der Test nicht die Sperre, sondern nur, dass ein
        // unmöglicher Ausgangszustand nicht heilt.
        try seedSource(sourceID: importing, in: container)
        try seedSource(sourceID: other, in: container)
        try seedHealableStock(container: container, sourceID: importing)
        try seedHealableStock(container: container, sourceID: other)

        let coordinator = SeriesDirectoryHealCoordinator()
        await coordinator.beginImport(sourceID: importing)
        await coordinator.ensureHealed(container: container, sourceIDs: [importing, other])

        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: importing) == true)
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: other) == false)
    }

    /// **Die gefährlichste Zusage:** Das Fenster muss sich auch dann schließen, wenn der Import
    /// SCHEITERT. Bliebe es offen, wäre die Heilung dieser Quelle für den Rest der Sitzung tot —
    /// und der Nutzer säße dauerhaft auf dem beschädigten Bestand, den B-609 reparieren soll.
    @Test func importWindowClosesEvenWhenTheImportFails() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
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
        try seedHealableStock(container: container, sourceID: source.id)

        let coordinator = SeriesDirectoryHealCoordinator()
        var importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.notConnectedToInternet) },
            store: store, cache: cache
        )
        importer.healCoordinator = coordinator

        await #expect(throws: (any Error).self) { _ = try await importer.import(source) }

        // Fenster ist zu: die Heilung läuft wieder.
        await coordinator.ensureHealed(container: container, sourceID: source.id)
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: source.id) == false)
    }

    /// Und beim Erfolgsfall ebenso — sonst bliebe jede erfolgreich importierte Quelle blockiert.
    @Test func importWindowClosesAfterSuccess() async throws {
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
        let playlist = """
        #EXTM3U
        #EXTINF:-1 group-title="Serien Top",Serie A S01E01
        http://host/series/1.mkv
        """

        let coordinator = SeriesDirectoryHealCoordinator()
        var importer = SourceImporter(
            transport: HTTPTransport { _ in Data(playlist.utf8) }, store: store, cache: cache
        )
        importer.healCoordinator = coordinator
        _ = try await importer.import(source)

        // Beobachtbar über eine Quelle, die NACH dem Import heilbedürftig gemacht wird: Läuft die
        // Heilung, war das Fenster zu. (Der Import selbst stempelt bereits, deshalb der Umweg.)
        let second = UUID()
        try seedSource(sourceID: second, in: container)
        try seedHealableStock(container: container, sourceID: second)
        await coordinator.beginImport(sourceID: second)
        await coordinator.endImport(sourceID: second)
        await coordinator.ensureHealed(container: container, sourceID: second)
        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: second) == false)
    }
}
