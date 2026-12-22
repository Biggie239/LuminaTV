import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-903: der Typ der Live-Reihenfolge und ihre Sortier-Deskriptoren.
@Suite struct LiveChannelSortOrderTests {
    @Test func gespeicherterWertUnbekanntOderFehlendErgibtAnbieterReihenfolge() {
        #expect(LiveChannelSortOrder(storedValue: nil) == .playlist)
        #expect(LiveChannelSortOrder(storedValue: "") == .playlist)
        #expect(LiveChannelSortOrder(storedValue: "gibtEsNicht") == .playlist)
        #expect(LiveChannelSortOrder(storedValue: "nameAsc") == .nameAsc)
        #expect(LiveChannelSortOrder(storedValue: "nameDesc") == .nameDesc)
        #expect(LiveChannelSortOrder(storedValue: "playlist") == .playlist)
    }

    /// Die Rohwerte stehen in den Einstellungen der Geräte; eine Umbenennung ließe die Wahl
    /// still auf den Vorgabewert zurückfallen.
    @Test func rohwerteSindFestgenagelt() {
        #expect(LiveChannelSortOrder.allCases.map(\.rawValue) == ["playlist", "nameAsc", "nameDesc"])
    }

    @Test func schluesselIstSortOrderLiveUndFaelltMitDerQuelle() {
        #expect(LiveChannelSortOrder.storageKey == "sortOrder.live")
        #expect(SourceScopedDefaultsReset.keys.contains(LiveChannelSortOrder.storageKey))
    }

    @Test func deskriptorenJeOrdnungUndNummernflagge() {
        for stamp in [true, false] {
            let titel = stamp ? SortDescriptor(\CachedChannel.sortTitle) : SortDescriptor(\CachedChannel.name)
            let titelRueckwaerts = stamp
                ? SortDescriptor(\CachedChannel.sortTitle, order: .reverse)
                : SortDescriptor(\CachedChannel.name, order: .reverse)
            for numbers in [true, false] {
                // A–Z und Z–A: Titel, dann die Gleichstandsschlüssel, nie Nummern.
                #expect(ChannelCacheRepository.liveSortDescriptors(
                    for: .nameAsc, usesSortTitle: stamp, usesChannelNumbers: numbers
                ) == [titel, SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.streamID)])
                #expect(ChannelCacheRepository.liveSortDescriptors(
                    for: .nameDesc, usesSortTitle: stamp, usesChannelNumbers: numbers
                ) == [titelRueckwaerts, SortDescriptor(\CachedChannel.importOrder, order: .reverse), SortDescriptor(\CachedChannel.streamID, order: .reverse)])
            }
            #expect(ChannelCacheRepository.liveSortDescriptors(
                for: .playlist, usesSortTitle: stamp, usesChannelNumbers: false
            ) == [SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.name), SortDescriptor(\CachedChannel.streamID)])
            #expect(ChannelCacheRepository.liveSortDescriptors(
                for: .playlist, usesSortTitle: stamp, usesChannelNumbers: true
            ) == [SortDescriptor(\CachedChannel.channelSortNumber), titel, SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.streamID)])
        }
    }
}
