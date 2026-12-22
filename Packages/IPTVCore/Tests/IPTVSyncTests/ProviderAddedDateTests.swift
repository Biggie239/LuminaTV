import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-462: Ehrliches Neuheits-Signal für Xtream-Filme — das Panel liefert `added` als
/// Unix-Sekunden-String; der Import persistiert daraus ein Datum am Cache-Eintrag.
/// M3U hat kein Signal und bleibt ohne Datum (Produktentscheid: kein Badge für M3U).
@Suite struct ProviderAddedDateTests {
    @Test func parsesUnixSecondsString() {
        let date = ImportMapping.providerAddedDate(from: "1752624000")
        #expect(date == Date(timeIntervalSince1970: 1_752_624_000))
    }

    @Test func rejectsGarbageAndEmptyValues() {
        #expect(ImportMapping.providerAddedDate(from: nil) == nil)
        #expect(ImportMapping.providerAddedDate(from: "") == nil)
        #expect(ImportMapping.providerAddedDate(from: "gestern") == nil)
        // Null/negativ sind keine ehrlichen Daten (Panel-Platzhalter).
        #expect(ImportMapping.providerAddedDate(from: "0") == nil)
        #expect(ImportMapping.providerAddedDate(from: "-5") == nil)
    }

    @Test func xtreamVODMappingCarriesAddedDate() {
        let stream = XtreamVODStream(
            num: 1, name: "Neuer Film", streamID: 42, streamIcon: nil,
            categoryID: "7", rating: nil, added: "1752624000", containerExtension: "mp4"
        )
        let dto = ImportMapping.xtreamVOD(stream)
        #expect(dto.providerAddedAt == Date(timeIntervalSince1970: 1_752_624_000))
    }

    @Test func cacheRoundtripPreservesAddedDate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let added = Date(timeIntervalSince1970: 1_752_624_000)

        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(
                streamID: "42", name: "Neuer Film", groupTitle: "Filme",
                kind: .vod, providerAddedAt: added
            )
        ])

        let snapshots = try await repo.channels(sourceID: sourceID)
        #expect(snapshots.map(\.providerAddedAt) == [added])
    }
}
