import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2, Plan §3.4, §9.3 und R3-5: Der Altpool (Sendungen ohne Quelle) wird von externen
/// Umschwenks und Räumwegen nie angefasst; der gewöhnliche Nachlauf räumt ihn nur noch, wenn keine
/// Playlist ihn mehr braucht.
@Suite struct EPGLegacyPoolTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func dto(_ title: String) -> CachedProgrammeDTO {
        CachedProgrammeDTO(channelTvgID: "tvg-1", title: title, start: start, stop: start.addingTimeInterval(900))
    }

    private func insertLegacyRow(_ title: String, in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: title, start: start, stop: start.addingTimeInterval(900), sourceID: nil
        ))
        try context.save()
    }

    private func legacyCount(in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == nil })
        )
    }

    /// Was die Lesung für diese Playlist jetzt zeigt (Altpool zählt für jede Quelle ohne Marker).
    private func nowTitle(of sourceID: UUID, in container: ModelContainer) async throws -> String? {
        try await ProgrammeStore(modelContainer: container)
            .nowNext(tvgID: "tvg-1", sourceID: sourceID, at: start.addingTimeInterval(300)).now?.title
    }

    // MARK: - C13: externer Umschwenk

    @Test func c13AnExternalSwapKeepsTheLegacyPool() async throws {
        let fx = try await ExternalEPGFixture()
        try insertLegacyRow("Alt", in: fx.container)
        let refresher = fx.refresher { _, _ in try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2)) }

        let outcome = try await refresher.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .updated(count: 2, truncated: false))
        #expect(try legacyCount(in: fx.container) == 1)
        #expect(try await fx.titles(sourceID: fx.entryID).count == 2)
    }

    // MARK: - C14: Räumwege

    @Test func c14TheEmptyPathWithKeepNeverTouchesTheLegacyPool() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let playlist = UUID()
        try seedSource(sourceID: playlist, in: container)
        try await cache.replaceProgrammes(sourceID: playlist, [dto("Eigen")])
        try insertLegacyRow("Alt", in: container)

        try await cache.replaceProgrammes(sourceID: playlist, [], epgOrigin: .unchanged, legacyPool: .keep)

        #expect(try await cache.programmes(sourceID: playlist).isEmpty, "der Leerpfad räumt das Programm")
        #expect(try legacyCount(in: container) == 1)
    }

    @Test func theOrdinarySwapStillReclaimsTheLegacyPoolWhenNobodyNeedsIt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let playlist = UUID()
        try seedSource(sourceID: playlist, in: container)
        try insertLegacyRow("Alt", in: container)

        try await cache.replaceProgrammes(sourceID: playlist, [dto("Frisch")])

        #expect(try legacyCount(in: container) == 0)
        #expect(try await nowTitle(of: playlist, in: container) == "Frisch")
    }

    // MARK: - C26 / R3-5

    @Test func c26AnImportOfAnotherPlaylistKeepsThePoolOfAPlaylistWithoutAMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let reader = UUID(), importer = UUID()
        try seedSource(sourceID: reader, in: container)
        try seedSource(sourceID: importer, in: container)
        try insertLegacyRow("Alt", in: container)
        #expect(try await nowTitle(of: reader, in: container) == "Alt")

        try await cache.replaceProgrammes(sourceID: importer, [dto("Von Q")])

        #expect(try await nowTitle(of: reader, in: container) == "Alt", "Ps Programm bleibt unverändert")
        #expect(try legacyCount(in: container) == 1)
    }

    @Test func c26ASkipOfAnotherPlaylistKeepsThePoolToo() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let reader = UUID(), skipper = UUID()
        try seedSource(sourceID: reader, in: container)
        try seedSource(sourceID: skipper, in: container)
        try insertLegacyRow("Alt", in: container)

        // Das Überspringen einer Playlist ohne EPG-Adresse: Leerpfad mit Herkunft räumen.
        try await cache.replaceProgrammes(sourceID: skipper, [], epgOrigin: .set(nil))

        #expect(try await nowTitle(of: reader, in: container) == "Alt")
        #expect(try legacyCount(in: container) == 1)
    }

    @Test func theLegacyPoolIsReclaimedOnceEveryPlaylistHasItsOwnMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let first = UUID(), second = UUID()
        try seedSource(sourceID: first, in: container)
        try seedSource(sourceID: second, in: container)
        try insertLegacyRow("Alt", in: container)

        try await cache.replaceProgrammes(sourceID: first, [dto("Erste")])
        #expect(try legacyCount(in: container) == 1, "zweite Playlist hat noch keinen Marker")
        try await cache.replaceProgrammes(sourceID: second, [dto("Zweite")])

        #expect(try legacyCount(in: container) == 0, "jetzt braucht niemand den Altpool mehr")
        #expect(try await nowTitle(of: first, in: container) == "Erste")
    }

    @Test func theLegacyPoolIsNeededOnlyByOtherPlaylistsWithoutAMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let importer = UUID(), other = UUID()
        try seedSource(sourceID: importer, in: container)
        #expect(try await !cache.legacyPoolIsNeeded(besides: importer), "keine andere Playlist")
        try seedSource(sourceID: other, in: container)
        #expect(try await cache.legacyPoolIsNeeded(besides: importer), "andere Playlist ohne Marker")
        try await cache.replaceProgrammes(sourceID: other, [dto("Eigen")])
        #expect(try await !cache.legacyPoolIsNeeded(besides: importer), "andere Playlist hat einen Marker")
    }

    // MARK: - C15 und C12

    @Test func c15DeletingASourceNeverClearsTheLegacyPool() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let playlist = UUID()
        try seedSource(sourceID: playlist, in: container)
        try await cache.replaceProgrammes(sourceID: playlist, [dto("Eigen")])
        try insertLegacyRow("Alt", in: container)

        try await cache.removeAll(sourceID: playlist)

        #expect(try legacyCount(in: container) == 1)
        #expect(try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == playlist })
        ) == 0)
    }

    @Test func c15DeletingAnExternalSourceClearsItsStoreButNotTheLegacyPool() async throws {
        let fx = try await ExternalEPGFixture()
        try insertLegacyRow("Alt", in: fx.container)
        _ = try await fx.refresher { _, _ in try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 1)) }
            .refreshEPGSource(entryID: fx.entryID)

        try await fx.device.repository.delete(entryID: fx.entryID)
        try await fx.cache.removeAll(sourceID: fx.entryID)

        #expect(try fx.rowCount(sourceID: fx.entryID) == 0)
        #expect(try legacyCount(in: fx.container) == 1)
    }

    @Test func c12ClearingAPlaylistsProgrammesNeverRemovesItsCatalog() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let playlist = UUID()
        try seedSource(sourceID: playlist, in: container)
        try await cache.replaceChannels(sourceID: playlist, [
            CachedChannelDTO(streamID: "1", name: "Eins", groupTitle: "News", kind: .live),
            CachedChannelDTO(streamID: "2", name: "Zwei", groupTitle: "News", kind: .live)
        ])
        try await cache.replaceProgrammes(sourceID: playlist, [dto("Eigen")])
        let groupsBefore = try ModelContext(container).fetchCount(
            FetchDescriptor<CachedChannelGroup>(predicate: #Predicate { $0.sourceID == playlist })
        )
        #expect(groupsBefore > 0)

        // Der Räumweg ist der Leerpfad (ein Umschwenk), nie `removeAll`.
        try await cache.replaceProgrammes(sourceID: playlist, [], epgOrigin: .unchanged, legacyPool: .keep)
        try await cache.removeCachesForDeletedSources()

        #expect(try await cache.channels(sourceID: playlist).count == 2)
        #expect(try ModelContext(container).fetchCount(
            FetchDescriptor<CachedChannelGroup>(predicate: #Predicate { $0.sourceID == playlist })
        ) == groupsBefore)
        #expect(try await cache.programmes(sourceID: playlist).isEmpty)
    }
}
