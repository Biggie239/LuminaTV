import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-712:** Die Maximum-Regel hängt in Produktion am spaltenbegrenzten SwiftData-Scan
/// (`seriesEpisodeIdentityScan.propertiesToFetch` inkl. `seasonNumber`/`episodeNumber`). Die reinen
/// Vergleichstests füttern Bindungen von Hand — dieser Store-Test belegt, dass die Projektion die
/// Werte nicht verliert und dadurch Backfill unterdrückt bzw. echten Zuwachs erkennt.
@Suite struct SeriesEpisodeMemoryProjectionTests {
    private static let gruppe = "Serien Top"
    private static let playlist = "abdruck-projektion"
    private static let seriesKey = "serie-a"

    private static let thresholds = SeriesEpisodeNewcomerComparison.Thresholds(
        massThresholdMinimumKnown: 1_000,
        massDropSurvivalFraction: 0.2,
        massArrivalUnknownFraction: 0.8,
        absoluteVanishedCap: 100_000
    )

    @Test func sichtbareStaffelFolgeAusDemScanSteuertDieMaximumRegel() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Sichtbarer Vorbestand: nur S06E20 — wird über replaceChannels persistiert und danach über
        // den echten Scan gelesen (nicht handgebaut).
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("s06e20", season: 6, number: 20)],
            playlistIdentity: Self.playlist
        )

        let generation = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: .series, in: ModelContext(container)
        )
        let known = try await repo.knownSeriesEpisodeIdentities(
            sourceID: sourceID, generation: generation
        )

        #expect(known.visible.count == 1)
        let visibleBinding = try #require(known.visible["key-s06e20"])
        #expect(visibleBinding.seriesKey == Self.seriesKey)
        #expect(visibleBinding.seasonNumber == 6)
        #expect(visibleBinding.episodeNumber == 20)

        // Backfill unter dem Maximum (S05E19) — darf keinen Neuzugang auslösen.
        let backfillImport = ChannelCacheRepository.importedSeriesEpisodeIdentities([
            episode("s06e20", season: 6, number: 20),
            episode("s05e19", season: 5, number: 19),
        ])
        let backfill = SeriesEpisodeNewcomerComparison.compare(
            visible: known.visible, remembered: known.remembered, imported: backfillImport,
            thresholds: Self.thresholds
        )
        #expect(backfill.suspended == false)
        #expect(backfill.newcomerSeriesKeys.isEmpty)

        // Echte Folge über dem Maximum (S06E21) — muss stempeln.
        let growthImport = ChannelCacheRepository.importedSeriesEpisodeIdentities([
            episode("s06e20", season: 6, number: 20),
            episode("s06e21", season: 6, number: 21),
        ])
        let growth = SeriesEpisodeNewcomerComparison.compare(
            visible: known.visible, remembered: known.remembered, imported: growthImport,
            thresholds: Self.thresholds
        )
        #expect(growth.newcomerSeriesKeys == [Self.seriesKey])
    }

    // MARK: - Hilfen

    private func episode(_ streamID: String, season: Int, number: Int) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID,
            name: "Serie A S\(String(format: "%02d", season))E\(String(format: "%02d", number))",
            logoURL: "http://logo/\(streamID).png",
            groupTitle: Self.gruppe,
            kind: .series,
            normalizedStreamKey: "key-\(streamID)",
            seriesKey: Self.seriesKey,
            seriesDisplayTitle: "Serie A",
            seasonNumber: season,
            episodeNumber: number
        )
    }
}
