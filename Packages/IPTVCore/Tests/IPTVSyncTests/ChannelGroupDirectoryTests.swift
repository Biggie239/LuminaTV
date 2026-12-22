import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für die Gruppen-Verzeichnis-Lese-API (B-415 — Daten-Ebene für die LiveTV-Gruppen-
/// Navigation): `liveGroups` liefert vorberechnete Gruppen-Summen für die Übersicht, `liveChannels`
/// liefert ein gedeckeltes, DB-seitig gefiltertes Fenster pro Gruppe. Wie die Gruppen-Summen beim
/// Schreiben gepflegt und für Bestands-Installationen nachträglich geheilt werden, deckt
/// `ChannelGroupMaintenanceTests.swift` ab (eigene Datei — eine Verantwortung pro Datei).
@Suite struct ChannelGroupDirectoryTests {
    @Test func liveGroupsCountsChannelsPerGroupAndSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "Das Erste", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "a2", name: "ZDF", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "a3", name: "BBC One", groupTitle: "UK", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceB, kind: .live, [
            CachedChannelDTO(streamID: "b1", name: "TF1", groupTitle: "FR", kind: .live),
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceA, sourceB], locks: .off)

        #expect(groups.count == 3)
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceA, groupTitle: "DE", channelCount: 2)))
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceA, groupTitle: "UK", channelCount: 1)))
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceB, groupTitle: "FR", channelCount: 1)))
    }

    @Test func liveGroupsIgnoresNonLiveKinds() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Der Film", groupTitle: "DE", kind: .vod),
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "s1", name: "Die Serie", groupTitle: "DE", kind: .series),
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 1)])
    }

    @Test func liveGroupsTreatsNilGroupTitleAsOhneGruppeBucket() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Kanal 1", groupTitle: nil, kind: .live),
            CachedChannelDTO(streamID: "l2", name: "Kanal 2", groupTitle: nil, kind: .live),
            CachedChannelDTO(streamID: "l3", name: "Kanal 3", groupTitle: "DE", kind: .live),
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceID, groupTitle: nil, channelCount: 2)))
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 1)))
    }

    @Test func liveGroupsSortsAlphabeticallyByGroupTitleWithNilFirst() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "K1", groupTitle: "Sport", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "K2", groupTitle: "News", kind: .live),
            CachedChannelDTO(streamID: "l3", name: "K3", groupTitle: nil, kind: .live),
            CachedChannelDTO(streamID: "l4", name: "K4", groupTitle: "Anime", kind: .live),
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups.map(\.groupTitle) == [nil, "Anime", "News", "Sport"])
    }

    @Test func liveGroupsFiltersToOnlyRequestedSourceIDs() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "A1", groupTitle: "DE", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceB, kind: .live, [
            CachedChannelDTO(streamID: "b1", name: "B1", groupTitle: "DE", kind: .live),
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceA], locks: .off)

        #expect(groups == [ChannelGroupSummary(sourceID: sourceA, groupTitle: "DE", channelCount: 1)])
    }

    @Test func liveGroupsReturnsEmptyForEmptySourceIDs() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)

        #expect(try await repo.liveGroups(sourceIDs: [], locks: .off).isEmpty)
    }

    // MARK: - liveChannels

    @Test func liveChannelsFiltersBySourceKindAndGroup() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "BBC One", groupTitle: "UK", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Der Film", groupTitle: "DE", kind: .vod),
        ])

        let channels = try await repo.liveChannels(sourceID: sourceID, groupTitle: "DE", limit: 10)

        #expect(channels.map(\.streamID) == ["l1"])
    }

    @Test func liveChannelsHandlesNilGroupTitleFilter() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Kanal Ohne Gruppe", groupTitle: nil, kind: .live),
            CachedChannelDTO(streamID: "l2", name: "Kanal Mit Gruppe", groupTitle: "DE", kind: .live),
        ])

        let channels = try await repo.liveChannels(sourceID: sourceID, groupTitle: nil, limit: 10)

        #expect(channels.map(\.streamID) == ["l1"])
    }

    /// Legacy-Lücke: Bestands-Zeilen aus der Zeit vor `ImportMapping
    /// .normalizedGroupTitle` können `groupTitle == ""` statt `nil` tragen (rohe Zeilen direkt
    /// über einen `ModelContext` eingefügt — am Import-Mapper vorbei, genau das Szenario, das die
    /// Legacy-Predicate-Erweiterung abfangen muss). `groupTitle: nil` muss BEIDE Varianten finden,
    /// sonst zerfällt eine Gruppe optisch in zwei UI-Zeilen.
    @Test func liveChannelsWithNilGroupTitleFindsLegacyEmptyStringVariantToo() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacyContext = ModelContext(container)
        legacyContext.insert(
            CachedChannel(streamID: "l1", name: "Ohne Gruppe (nil)", groupTitle: nil, kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l2", name: "Ohne Gruppe (leer)", groupTitle: "", kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l3", name: "Mit Gruppe", groupTitle: "DE", kind: .live, sourceID: sourceID)
        )
        try legacyContext.save()

        let channels = try await repo.liveChannels(sourceID: sourceID, groupTitle: nil, limit: 10)

        #expect(Set(channels.map(\.streamID)) == ["l1", "l2"])
    }

    @Test func liveChannelsSortsByName() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Zebra", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "Anton", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l3", name: "Mitte", groupTitle: "DE", kind: .live),
        ])

        let channels = try await repo.liveChannels(sourceID: sourceID, groupTitle: "DE", limit: 10)

        #expect(channels.map(\.name) == ["Anton", "Mitte", "Zebra"])
    }

    @Test func liveChannelsRespectsLimitAndOffsetWindow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let dtos = (0..<10).map {
            CachedChannelDTO(
                streamID: "l\($0)", name: "Kanal \(String(format: "%02d", $0))", groupTitle: "DE", kind: .live
            )
        }
        try await repo.replaceChannels(sourceID: sourceID, dtos)

        let firstPage = try await repo.liveChannels(sourceID: sourceID, groupTitle: "DE", limit: 3, offset: 0)
        let secondPage = try await repo.liveChannels(sourceID: sourceID, groupTitle: "DE", limit: 3, offset: 3)
        let lastPartialPage = try await repo.liveChannels(sourceID: sourceID, groupTitle: "DE", limit: 3, offset: 9)

        #expect(firstPage.map(\.name) == ["Kanal 00", "Kanal 01", "Kanal 02"])
        #expect(secondPage.map(\.name) == ["Kanal 03", "Kanal 04", "Kanal 05"])
        #expect(lastPartialPage.map(\.name) == ["Kanal 09"])
    }

    @Test func liveChannelsLeavesOtherSourceUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "A1", groupTitle: "DE", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceB, kind: .live, [
            CachedChannelDTO(streamID: "b1", name: "B1", groupTitle: "DE", kind: .live),
        ])

        let channels = try await repo.liveChannels(sourceID: sourceA, groupTitle: "DE", limit: 10)

        #expect(channels.map(\.streamID) == ["a1"])
    }

    @Test func liveChannelsReturnsEmptyForZeroLimit() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "A1", groupTitle: "DE", kind: .live),
        ])

        #expect(try await repo.liveChannels(sourceID: sourceID, groupTitle: "DE", limit: 0).isEmpty)
    }

    // MARK: - Kind-generalisierte API (B-410 Teil 2, `SourceChannelListView`-Gruppen-Navigation)

    @Test func groupsWithVodKindReturnsOnlyVodGroups() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live)
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Film A", groupTitle: "Action", kind: .vod),
            CachedChannelDTO(streamID: "v2", name: "Film B", groupTitle: "Action", kind: .vod)
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "s1", name: "Serie A", groupTitle: "Drama", kind: .series)
        ])

        let vodGroups = try await repo.groups(sourceIDs: [sourceID], kind: .vod, locks: .off)

        #expect(vodGroups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "Action", channelCount: 2)])
    }

    @Test func channelsWithSeriesKindFiltersToSeriesOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "Drama", kind: .live)
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "s1", name: "Breaking Bad", groupTitle: "Drama", kind: .series)
        ])

        let channels = try await repo.channels(sourceID: sourceID, kind: .series, groupTitle: "Drama", limit: 10)

        #expect(channels.map(\.streamID) == ["s1"])
        #expect(channels.allSatisfy { $0.kind == .series })
    }

    @Test func groupsSelfHealsPerKindIndependently() async throws {
        // Eine Bestands-Quelle mit VOD-Kanälen ohne Gruppen-Zeilen (am Repository vorbei
        // eingefügt) — `groups(sourceIDs:kind: .vod)` muss NUR den `.vod`-Bestand heilen, nicht
        // fälschlich auf `.live`-Gruppen-Zeilen (die für diese Quelle gar nicht existieren) warten.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacyContext = ModelContext(container)
        legacyContext.insert(
            CachedChannel(streamID: "v1", name: "Film A", groupTitle: "Action", kind: .vod, sourceID: sourceID)
        )
        try legacyContext.save()

        let vodGroups = try await repo.groups(sourceIDs: [sourceID], kind: .vod, locks: .off)

        #expect(vodGroups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "Action", channelCount: 1)])
    }

    // MARK: - B-439 Sortier-Optionen

}
