import Foundation
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// Gerätebefund 2026-10-13: Nach dem ersten Import stand die Erwachsenen-Kategorie auf der Bühne,
/// weil die Vorauswahl schlicht die größte Gruppe nahm.
@Suite struct AdultGroupClassifierTests {
    private let sourceID = UUID()

    private func group(_ title: String?, count: Int, adult: Int = 0) -> ChannelGroupSummary {
        ChannelGroupSummary(
            sourceID: sourceID, groupTitle: title, channelCount: count, adultChannelCount: adult
        )
    }

    @Test(arguments: [
        "FOR ADULTS", "XXX", "|DE| EROTIK", "18+ Movies", "Filme +18", "Für Erwachsene",
        "Adult Movies", "VOD | Porno", "FSK 18", "Ab 18"
    ])
    func adultNamesAreRecognised(title: String) {
        #expect(AdultGroupClassifier.isAdultTitle(title))
    }

    @Test(arguments: [
        "Young Adult", "Adult Swim", "Essex Films", "|DE| FILME 1990-2023", "NETFLIX MOVIES",
        "Filme ab 1980", "Top 180", ""
    ])
    func ordinaryNamesStayOrdinary(title: String) {
        #expect(!AdultGroupClassifier.isAdultTitle(title))
    }

    @Test func aMissingNameIsNotAdult() {
        #expect(!AdultGroupClassifier.isAdultTitle(nil))
    }

    /// Das Kennzeichen zählt erst als Mehrheit: Beim Testanbieter trug eine gewöhnliche
    /// Filmkategorie genau einen markierten Titel.
    @Test func theProviderFlagCountsOnlyAsAMajority() {
        #expect(AdultGroupClassifier.isAdult(group("Sammlung", count: 10, adult: 6)))
        #expect(!AdultGroupClassifier.isAdult(group("Sammlung", count: 10, adult: 5)))
        #expect(!AdultGroupClassifier.isAdult(group("Italienische Filme", count: 800, adult: 1)))
    }

    @Test func theLargestGroupIsSkippedWhenItIsAdult() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("FOR ADULTS", count: 14_879), group("|DE| FILME", count: 6_437)],
            stored: .unset
        )
        #expect(result.selected?.groupTitle == "|DE| FILME")
    }

    @Test func aFlaggedGroupWithAnInnocentNameIsSkippedToo() {
        let list = DiscoverGroupSelectionResolver.resolveList(
            available: [group("Spezial", count: 900, adult: 900), group("Drama", count: 40)],
            stored: .unset
        )
        #expect(list.map(\.groupTitle) == ["Drama"])
    }

    /// Eine Quelle, die nur solche Kategorien führt, bleibt nicht leer.
    @Test func aSourceWithOnlyAdultGroupsKeepsTheOldOrder() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("XXX", count: 9), group("Erotik", count: 4)], stored: .unset
        )
        #expect(result.selected?.groupTitle == "XXX")
    }

    /// Die Regel betrifft nur die Vorauswahl — eine bewusste Wahl bleibt bestehen.
    @Test func anExplicitChoiceIsRespected() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("XXX", count: 9), group("Drama", count: 4)],
            stored: .selected(groupTitle: "XXX")
        )
        #expect(result.selected?.groupTitle == "XXX")
        #expect(!result.shouldPersist)
    }

    @Test func theImportCarriesTheProviderFlagIntoTheGroupRow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let source = UUID()
        try seedSource(sourceID: source, in: container)

        try await repo.replaceChannels(sourceID: source, kind: .vod, [
            CachedChannelDTO(streamID: "1", name: "A", groupTitle: "Spezial", kind: .vod, isAdult: true),
            CachedChannelDTO(streamID: "2", name: "B", groupTitle: "Spezial", kind: .vod, isAdult: true),
            CachedChannelDTO(streamID: "3", name: "C", groupTitle: "Drama", kind: .vod),
        ])

        let groups = try await repo.groups(sourceIDs: [source], kind: .vod, locks: .off)
        #expect(groups.first { $0.groupTitle == "Spezial" }?.adultChannelCount == 2)
        #expect(groups.first { $0.groupTitle == "Drama" }?.adultChannelCount == 0)
    }

    /// Panels senden das Kennzeichen als Zahl oder als Text — und manche gar nicht.
    @Test(arguments: [(#""is_adult": 1,"#, true), (#""is_adult": "1","#, true),
                      (#""is_adult": "0","#, false), ("", false)])
    func theFlagIsReadFromTheMovieList(field: String, expected: Bool) throws {
        let json = Data(#"{\#(field) "stream_id": 7, "name": "Titel"}"#.utf8)
        let stream = try JSONDecoder().decode(XtreamVODStream.self, from: json)
        #expect(ImportMapping.xtreamVOD(stream).isAdult == expected)
    }
}
