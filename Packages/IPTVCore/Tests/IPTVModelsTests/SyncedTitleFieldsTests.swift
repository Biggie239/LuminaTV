import Testing
import Foundation
import SwiftData
@testable import IPTVModels

/// B-908 P3: der Trichter der fünf titelbezogenen Sync-Felder (Plan §21.2, §21.9).
@Suite struct SyncedTitleFieldsTests {
    private func open<T>(_ body: () throws -> T) rethrows -> T {
        try TitleGroupingReleaseGate.$testOverride.withValue(true, operation: body)
    }

    private func progress() -> WatchProgress {
        WatchProgress(streamID: "1", sourceID: UUID(), kind: .series, positionSeconds: 10)
    }

    @Test func dasBuildGateIstZuUndOhneNahtGilltDerBuildWert() {
        let build = TitleGroupingReleaseGate.buildIsOpen
        #expect(TitleGroupingReleaseGate.isOpen == build)
        TitleGroupingReleaseGate.$testOverride.withValue(!build) { #expect(TitleGroupingReleaseGate.isOpen == !build) }
        #expect(TitleGroupingReleaseGate.isOpen == build, "die Naht gilt nur im Gültigkeitsbereich")
    }

    @Test func geschlossenesGateSchreibtNichtsUndMeldetKeineAenderung() {
        let row = progress(), favorite = FavoriteChannel(channelStreamID: "1", sourceID: UUID(), kind: .vod)
        TitleGroupingReleaseGate.$testOverride.withValue(false) {
            #expect(!SyncedTitleFields.fill(row, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p"))
            #expect(!SyncedTitleFields.fill(favorite, titleKey: "t:1"))
        }
        #expect(row.titleKey == nil && row.seasonNumber == nil && row.episodeNumber == nil && row.parentSeriesStreamID == nil)
        #expect(favorite.titleKey == nil)
    }

    @Test func geoeffnetesGateFuelltLeereFelder() {
        let row = progress(), favorite = FavoriteChannel(channelStreamID: "1", sourceID: UUID(), kind: .vod)
        open {
            #expect(SyncedTitleFields.fill(row, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p"))
            #expect(SyncedTitleFields.fill(favorite, titleKey: "t:1"))
        }
        #expect(row.titleKey == "t:1" && row.seasonNumber == 1 && row.episodeNumber == 2 && row.parentSeriesStreamID == "p")
        #expect(favorite.titleKey == "t:1")
    }

    @Test func k1VorbelegteWerteBleibenUnveraendert() {
        let row = progress(), favorite = FavoriteChannel(channelStreamID: "1", sourceID: UUID(), kind: .vod)
        open {
            SyncedTitleFields.fill(row, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p")
            SyncedTitleFields.fill(favorite, titleKey: "t:1")
            #expect(!SyncedTitleFields.fill(row, titleKey: "t:2", seasonNumber: 9, episodeNumber: 9, parentSeriesStreamID: "q"))
            #expect(!SyncedTitleFields.fill(favorite, titleKey: "t:2"))
        }
        #expect(row.titleKey == "t:1" && row.seasonNumber == 1 && row.episodeNumber == 2 && row.parentSeriesStreamID == "p")
        #expect(favorite.titleKey == "t:1")
    }

    @Test func nurLeeresWirdGefuelltEinzelneFelderUnabhaengig() {
        let row = progress()
        open {
            SyncedTitleFields.fill(row, seasonNumber: 3)
            #expect(SyncedTitleFields.fill(row, titleKey: "t:1", seasonNumber: 4, episodeNumber: 5))
        }
        #expect(row.seasonNumber == 3, "gesetzte Staffel bleibt")
        #expect(row.titleKey == "t:1" && row.episodeNumber == 5)
    }

    @Test func leereEingabenSchreibenNichts() {
        let row = progress(), favorite = FavoriteChannel(channelStreamID: "1", sourceID: UUID(), kind: .vod)
        open {
            #expect(!SyncedTitleFields.fill(row, titleKey: "", parentSeriesStreamID: ""))
            #expect(!SyncedTitleFields.fill(row))
            #expect(!SyncedTitleFields.fill(favorite, titleKey: ""))
            #expect(!SyncedTitleFields.fill(favorite, titleKey: nil))
        }
        #expect(row.titleKey == nil && row.parentSeriesStreamID == nil && favorite.titleKey == nil)
    }

    @Test func eineLeereZeichenketteGiltAlsLeerUndWirdGefuellt() {
        let row = progress()
        row.titleKey = ""            // modulintern erreichbar (@testable): ein leerer String statt nil
        row.parentSeriesStreamID = ""
        open { _ = SyncedTitleFields.fill(row, titleKey: "t:1", parentSeriesStreamID: "p") }
        #expect(row.titleKey == "t:1" && row.parentSeriesStreamID == "p")
    }

    @Test func gefuellteFelderUeberstehenSpeichernUndNeuLesen() throws {
        let container = try ModelContainer(
            for: WatchProgress.self, FavoriteChannel.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let row = progress()
        context.insert(row)
        open { _ = SyncedTitleFields.fill(row, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p") }
        try context.save()
        let fresh = try #require(try ModelContext(container).fetch(FetchDescriptor<WatchProgress>()).first)
        #expect(fresh.titleKey == "t:1" && fresh.parentSeriesStreamID == "p" && fresh.seasonNumber == 1)
    }
}
