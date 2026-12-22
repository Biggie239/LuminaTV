import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-503: Versionierte Nachheilung des Serien-Verzeichnisses — Bestände, deren Ableitung mit
/// einer älteren `SeriesGrouping`-Version gebaut wurde (Marker `S01 E01` nicht erkannt → voller
/// Episodenname als Schlüssel), werden beim Lesen einmalig neu abgeleitet; frische Importe
/// stempeln die aktuelle Version und heilen nie erneut.
@Suite struct SeriesDirectoryRehealTests {
    /// Simuliert den belegten Gerätebestand: Die B-425-Ableitung kannte nur `S01E01` — Quellen
    /// mit `S01 E01` bekamen den VOLLEN Episodennamen als Schlüssel, eine Verzeichnis-Zeile pro
    /// Episode und keine Staffelnummern. Kein Ableitungs-Versionsstempel (Legacy).
    private func seedWronglyKeyedLegacyStore(container: ModelContainer, sourceID: UUID) throws {
        let context = ModelContext(container)
        let episodes = [
            ("w1", "The Walking Dead S01 E01"),
            ("w2", "The Walking Dead S01 E02"),
            ("w3", "Better Call Saul S02 E03")
        ]
        for (offset, (streamID, name)) in episodes.enumerated() {
            let wrongKey = name.lowercased()
            context.insert(CachedChannel(
                streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
                groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
                normalizedStreamKey: "key-\(streamID)",
                seriesKey: wrongKey, seasonNumber: nil, episodeNumber: nil, importOrder: offset
            ))
            context.insert(CachedSeries(
                sourceID: sourceID, groupTitle: "Serien Top", seriesKey: wrongKey,
                displayTitle: name, logoURL: "http://logo/\(streamID).png",
                episodeCount: 1, importOrder: offset
            ))
        }
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 3
        ))
        try context.save()
    }

    @Test func versionedRehealRegroupsWronglyKeyedLegacyStore() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedWronglyKeyedLegacyStore(container: container, sourceID: sourceID)

        // Die veraltete Ableitung (kein/alter Versionsstempel) wird neu gerechnet — aus drei
        // Pseudo-Serien werden zwei echte, mit Staffel-/Folgennummern am Kanal.
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let healed = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(healed.map(\.displayTitle) == ["Better Call Saul", "The Walking Dead"])
        #expect(healed.map(\.episodeCount) == [1, 2])

        let episodes = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "the walking dead", groupTitle: "Serien Top", seasonNumber: nil
        )
        #expect(episodes.map(\.streamID) == ["w1", "w2"])
        #expect(episodes.map(\.seasonNumber) == [1, 1])
        #expect(episodes.map(\.episodeNumber) == [1, 2])

        // Gruppen-Zähler zählt nach der Heilung SERIEN (2), nicht Episoden (3).
        let groups = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(groups.map(\.channelCount) == [2])
    }

    @Test func rehealIsIdempotentAcrossReads() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedWronglyKeyedLegacyStore(container: container, sourceID: sourceID)

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let first = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let second = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(first == second)
    }

    /// B-528 Fall B (Heal-/Rederive-Pfad): erste gesichtete Episode ohne Logo, zweite mit — der
    /// Rederive-Pfad (`rederiveSeriesChannels`) darf die Serie nicht dauerhaft posterlos lassen.
    @Test func rehealKeepsFirstNonEmptyEpisodeLogo() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        let episodes = [
            ("w1", "The Walking Dead S01 E01", ""),
            ("w2", "The Walking Dead S01 E02", "http://logo/w2.png")
        ]
        for (offset, (streamID, name, logoURL)) in episodes.enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: name, logoURL: logoURL,
                groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
                normalizedStreamKey: "key-\(streamID)",
                seriesKey: name.lowercased(), seasonNumber: nil, episodeNumber: nil, importOrder: offset
            ))
        }
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 2
        ))
        try context.save()

        // Kein Versionsstempel → `rederiveSeriesChannels` gruppiert beide Episoden unter
        // derselben (neu abgeleiteten) Identität neu.
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let healed = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(healed.count == 1)
        #expect(healed[0].logoURL == "http://logo/w2.png")
    }

    @Test func freshImportIsNotRehealedOnRead() async throws {
        // Ein Import mit aktuellem Code stempelt die Ableitungs-Version — der Lesepfad darf
        // danach NICHT erneut ableiten. Beobachtbar über eine manuelle Verzeichnis-Änderung,
        // die ein Heal überschreiben würde: sie muss stehen bleiben.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(
                streamID: "e1", name: "Show A S01E01", logoURL: "http://logo/e1.png",
                groupTitle: "Serien Top", kind: .series,
                normalizedStreamKey: "key-e1",
                seriesKey: "show a", seriesDisplayTitle: "Show A",
                seasonNumber: 1, episodeNumber: 1
            )
        ])

        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        rows.first?.displayTitle = "Manuell geändert"
        try context.save()

        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.map(\.displayTitle) == ["Manuell geändert"])
    }
}
