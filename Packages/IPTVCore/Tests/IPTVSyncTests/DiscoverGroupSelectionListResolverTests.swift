import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// Auflösung der Entdecken-Liste gegen die real vorhandenen Gruppen (B-786 Teil 1, PR 1).
@Suite struct DiscoverGroupSelectionListResolverTests {
    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func group(_ title: String?, count: Int) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: sourceID, groupTitle: title, channelCount: count)
    }

    private var available: [ChannelGroupSummary] {
        [group("Action", count: 30), group("Doku", count: 90), group(nil, count: 5)]
    }

    // MARK: - Leere Gruppenliste

    @Test func emptyAvailableYieldsNothing() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: [], stored: .selected(groupTitles: ["Action"])
        )

        #expect(selected.isEmpty)
    }

    // MARK: - Die drei Zustände

    /// Noch nie gewählt: dieselbe Fallback-Gruppe wie beim Einzelwert, nur als Anzeige.
    @Test func unsetFallsBackToLargestGroup() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .unset
        )

        #expect(selected.map(\.groupTitle) == ["Doku"])
    }

    /// Der Listen-Anzeige-Fallback muss dieselbe Gruppe sein wie der Einzelwert-Fallback — sonst
    /// würden die beiden Wege bei derselben Quelle verschiedene Kategorien einsetzen. Schreiben
    /// bleibt der Einzelwert-Pfad der Bühne.
    @Test func unsetFallbackMatchesSingleValueFallback() {
        let list = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .unset
        )
        let single = DiscoverGroupSelectionResolver.resolve(
            available: available, stored: .unset
        )

        #expect(list.first == single.selected)
        #expect(single.shouldPersist)
    }

    /// Bewusst leer ist eine Entscheidung, keine Lücke — sie wird nicht geheilt.
    @Test func deliberatelyEmptyListStaysEmptyAndIsNotHealed() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .selected(groupTitles: [])
        )

        #expect(selected.isEmpty)
    }

    @Test func keepsStoredOrderRatherThanAvailableOrder() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .selected(groupTitles: ["Doku", "Action"])
        )

        #expect(selected.map(\.groupTitle) == ["Doku", "Action"])
    }

    @Test func resolvesNilBucketAsARegularEntry() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .selected(groupTitles: [nil, "Action"])
        )

        #expect(selected.map(\.groupTitle) == [nil, "Action"])
    }

    // MARK: - Tote Einträge

    /// Der Kern: Ein weggefallener Eintrag wird übersprungen, aber nicht aus dem Speicher
    /// gelöscht — sonst käme eine nur ausgeblendete Kategorie nach dem Wiedereinblenden nicht
    /// zurück.
    @Test func skipsMissingEntriesWithoutRemovingThemFromStorage() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available,
            stored: .selected(groupTitles: ["Action", "Weggefallen", "Doku"])
        )

        #expect(selected.map(\.groupTitle) == ["Action", "Doku"])
    }

    /// Erst wenn ALLE Einträge tot sind, greift der Anzeige-Fallback.
    @Test func allEntriesMissingFallsBackToLargestGroup() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .selected(groupTitles: ["Weg", "AuchWeg"])
        )

        #expect(selected.map(\.groupTitle) == ["Doku"])
    }

    // MARK: - Deckel und Dubletten

    @Test func capsResolvedListAtLimit() {
        let many = [
            group("A", count: 10), group("B", count: 9),
            group("C", count: 8), group("D", count: 7)
        ]

        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: many, stored: .selected(groupTitles: ["A", "B", "C", "D"]), limit: 2
        )

        #expect(selected.map(\.groupTitle) == ["A", "B"])
    }

    /// Ein zu langer gespeicherter Stand darf nicht am Deckel vorbei — der Lader schneidet
    /// eigenständig ab, nicht nur der Wähler.
    @Test func storedOverflowIsCutByResolverNotJustByWriter() {
        let many = [group("A", count: 10), group("B", count: 9), group("C", count: 8)]

        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: many, stored: .selected(groupTitles: ["A", "B", "C"]), limit: 1
        )

        #expect(selected.map(\.groupTitle) == ["A"])
    }

    @Test func dropsDuplicateEntries() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: .selected(groupTitles: ["Action", "Action", "Doku"])
        )

        #expect(selected.map(\.groupTitle) == ["Action", "Doku"])
    }

    /// Eine Dublette darf keinen Platz unter dem Deckel verbrauchen.
    @Test func duplicatesDoNotConsumeLimitSlots() {
        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: available,
            stored: .selected(groupTitles: ["Action", "Action", "Doku"]),
            limit: 2
        )

        #expect(selected.map(\.groupTitle) == ["Action", "Doku"])
    }

    // MARK: - Fallback-Ordnung

    /// Gleiche Anzahl → alphabetisch früher gewinnt; benannte Gruppen vor „Ohne Gruppe".
    /// Dieselbe Ordnung wie beim Einzelwert, hier über die geteilte `largestGroup`-Naht geprüft.
    @Test func fallbackPrefersLargerThenAlphabeticallyEarlier() {
        let tied = [group("Zebra", count: 10), group("Anfang", count: 10), group(nil, count: 10)]

        let selected = DiscoverGroupSelectionResolver.resolveList(
            available: tied, stored: .unset
        )

        #expect(selected.map(\.groupTitle) == ["Anfang"])
    }
}

/// B-786: Welcher Kategorie die Start-Bühne folgt, solange sie keine eigene Wahl hat.
///
/// Die Beschriftung verspricht „Wie die erste Filme-Reihe" — also die erste Reihe, die es
/// wirklich noch gibt, nicht den ersten gespeicherten Eintrag.
@Suite struct StageFollowSelectionTests {
    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func group(_ title: String?, count: Int) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: sourceID, groupTitle: title, channelCount: count)
    }

    private var available: [ChannelGroupSummary] {
        [group("Action", count: 30), group("Doku", count: 90), group(nil, count: 5)]
    }

    private func follow(
        _ stored: DiscoverGroupSelectionListState,
        available: [ChannelGroupSummary]? = nil
    ) -> DiscoverGroupSelectionState {
        DiscoverGroupSelectionResolver.stageFollowSelection(
            available: available ?? self.available, storedList: stored
        )
    }

    @Test func followsTheFirstEntry() {
        #expect(follow(.selected(groupTitles: ["Action", "Doku"])) == .selected(groupTitle: "Action"))
    }

    /// Der Kern des Befunds: Fehlt der erste Eintrag, zeigen die Reihen den zweiten — also muss
    /// die Bühne ihm folgen und nicht mangels des ersten auf die größte Gruppe fallen.
    @Test func skipsAMissingFirstEntryAndFollowsTheFirstVisibleOne() {
        #expect(follow(.selected(groupTitles: ["Weggefallen", "Doku"])) == .selected(groupTitle: "Doku"))
    }

    @Test func followsTheNilBucketWhenItIsFirst() {
        #expect(follow(.selected(groupTitles: [nil, "Action"])) == .selected(groupTitle: nil))
    }

    /// Nie gewählt: Die Bühne geht ihren eigenen Weg (größte Gruppe), ohne einen geerbten
    /// Fallback festzuschreiben.
    @Test func unsetStaysUnset() {
        #expect(follow(.unset) == .unset)
    }

    /// Bewusst leere Filmliste — die Bühne hängt dann an nichts, statt an einer Kategorie zu
    /// hängen, die es nicht gibt.
    @Test func deliberatelyEmptyListYieldsUnset() {
        #expect(follow(.selected(groupTitles: [])) == .unset)
    }

    /// Alle Einträge weggefallen: kein geerbter Fallback. Die Listen-Auflösung setzt hier die
    /// größte Gruppe nur als Anzeige ein — das darf die Bühne NICHT übernehmen, sonst folgte sie
    /// ab da nicht mehr den Entdecken-Reihen.
    @Test func allEntriesMissingYieldsUnsetRatherThanTheInheritedFallback() {
        #expect(follow(.selected(groupTitles: ["Weg", "AuchWeg"])) == .unset)
    }

    @Test func emptyDirectoryYieldsUnset() {
        #expect(follow(.selected(groupTitles: ["Action"]), available: []) == .unset)
    }
}
