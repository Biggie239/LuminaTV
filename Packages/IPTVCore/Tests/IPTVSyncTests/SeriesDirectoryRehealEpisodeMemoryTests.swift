import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726 PR2, Schritt F:** Die Selbstheilung des Serien-Verzeichnisses
/// (`SeriesDirectoryReheal`) darf weder eine neue Episode erfinden noch einen Serienzeitpunkt
/// ändern — sie rechnet nur eine Ableitung neu, sie beobachtet keinen Zugang.
///
/// **Der Ist-Zustand hält diese Zusage bereits** (`healSeriesIfNeededWhileHoldingCacheGate` liest
/// `existingSeriesFirstSeen` und trägt jeden vorhandenen Stempel unverändert weiter, inklusive
/// `nil`; sie ruft nirgends `CachedSeriesEpisodeMemory` auf). Dieser Test ist deshalb die
/// Lieferung selbst — kein Produktivcode wurde für ihn angefasst.
@Suite struct SeriesDirectoryRehealEpisodeMemoryTests {
    private func seedLegacyStoreWithStamp(
        container: ModelContainer, sourceID: UUID, stamp: Date?
    ) throws {
        // Der Kanal trägt bewusst den (vor der Heilung typischen) VOLLEN Episodennamen als
        // Schlüssel — das löst `needsSeriesDirectoryHeal` aus. Die vorhandene Verzeichnis-Zeile
        // trägt dagegen absichtlich schon die Identität, die die Heilung auch NACHHER ableitet
        // ("the walking dead", wie in `SeriesDirectoryRehealTests`) — nur so ist der Stempel
        // derselben Identität vor und nach der Heilung zuordenbar und die Zusage „unverändert
        // weitergetragen" überhaupt prüfbar. Eine andere Vorher-Identität würde stattdessen den
        // bereits an anderer Stelle geprüften Fall „Serie wurde umbenannt" testen.
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "w1", name: "The Walking Dead S01 E01", groupTitle: "Serien Top",
            kind: .series, sourceID: sourceID, normalizedStreamKey: "key-w1",
            seriesKey: "the walking dead s01 e01", importOrder: 0
        ))
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "Serien Top", seriesKey: "the walking dead",
            displayTitle: "The Walking Dead", episodeCount: 1, importOrder: 0,
            firstSeenAt: stamp
        ))
        context.insert(CachedChannelGroup(sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 1))
        try context.save()
    }

    /// Heilung an einer Serie, die bereits einen Stempel trug: Er bleibt exakt derselbe — die
    /// Heilung darf ihn weder löschen noch erneuern.
    @Test func heilungTraegtEinenVorhandenenStempelUnveraendertWeiter() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try seedLegacyStoreWithStamp(container: container, sourceID: sourceID, stamp: stamp)

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])

        let healed = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(healed.map(\.firstSeenAt) == [stamp])
    }

    /// Heilung an einer Serie ohne Stempel: bleibt ungestempelt — die Heilung erfindet keinen
    /// Zugang.
    @Test func heilungErfindetKeinenStempelFuerEineUngestempelteSerie() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedLegacyStoreWithStamp(container: container, sourceID: sourceID, stamp: nil)

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])

        let healed = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(healed.map(\.firstSeenAt) == [Date?.none])
    }

    /// Die Heilung erzeugt keine Episoden-Erinnerung — sie beobachtet keinen Zugang, sondern
    /// rechnet nur eine Ableitung neu.
    @Test func heilungErzeugtKeineEpisodenErinnerung() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedLegacyStoreWithStamp(container: container, sourceID: sourceID, stamp: nil)

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])

        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(rows.isEmpty)
    }
}
