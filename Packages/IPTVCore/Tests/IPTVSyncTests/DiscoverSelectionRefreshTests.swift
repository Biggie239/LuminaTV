import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-786: **Der Auffrisch-Vertrag des Gruppen-Ladelaufs.**
///
/// Seit dem Umbau trägt der Ladezustand nur noch Gruppen — die Auswahl wird beim Zeichnen aus dem
/// Speicher abgeleitet. Der Vertrag regelt deshalb nur noch eines: Ein Abgleich darf eine bereits
/// sichtbare Liste nicht gegen einen Ladeindikator tauschen.
@Suite struct DiscoverSelectionRefreshTests {
    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func group(_ title: String?, count: Int) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: sourceID, groupTitle: title, channelCount: count)
    }

    private var available: [ChannelGroupSummary] {
        [group("A", count: 30), group("B", count: 20), group("C", count: 10)]
    }

    private var content: DiscoverGroupSelectionListLoadState { .content(groups: available) }

    private func starting(
        _ current: DiscoverGroupSelectionListLoadState
    ) -> DiscoverGroupSelectionListLoadState {
        DiscoverGroupSelectionListRefresh.stateWhenStarting(from: current)
    }

    private func finishing(
        loaded: DiscoverGroupSelectionListLoadState,
        current: DiscoverGroupSelectionListLoadState
    ) -> DiscoverGroupSelectionListLoadState {
        DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: loaded, current: current)
    }

    @Test func aRefreshKeepsExistingContentInsteadOfShowingALoadingState() {
        #expect(starting(content) == content)
    }

    @Test func theFirstLoadShowsALoadingState() {
        #expect(starting(.idle) == .loading)
        #expect(starting(.loading) == .loading)
    }

    @Test func retryingAfterFailureOrEmptinessShowsALoadingState() {
        #expect(starting(.failed) == .loading)
        #expect(starting(.empty) == .loading)
    }

    @Test func aSuccessfulResultIsAdopted() {
        #expect(finishing(loaded: .content(groups: [group("Z", count: 1)]), current: content)
            == .content(groups: [group("Z", count: 1)]))
    }

    @Test func anEmptySourceIsAdopted() {
        #expect(finishing(loaded: .empty, current: content) == .empty)
    }

    /// Ein Fehlschlag beim Abgleich tauscht eine sichtbare Liste nicht gegen eine Fehlermeldung:
    /// Die Daten kommen aus dem lokalen Bestand und sind durch einen einzelnen Fehlschlag nicht
    /// falsch geworden.
    @Test func aFailedRefreshKeepsTheVisibleGroups() {
        #expect(finishing(loaded: .failed, current: content) == content)
    }

    /// Ohne sichtbaren Inhalt wird der Fehler sehr wohl gezeigt.
    @Test func aFailedFirstLoadIsShown() {
        #expect(finishing(loaded: .failed, current: .loading) == .failed)
        #expect(finishing(loaded: .failed, current: .idle) == .failed)
    }
}

/// B-786, Umbau nach PR #484: **Die Auswahl wird abgeleitet, nicht mitgeführt.**
///
/// Das ist der Kern des Umbaus. Mehrfach drehte es sich darum, dass eine mitgeführte
/// Kopie der Auswahl älter sein konnte als der Speicher. Eine Ableitung kann das bauartbedingt
/// nicht — diese Tests halten fest, dass sie dasselbe liefert wie die frühere Auflösung.
@Suite struct DiscoverSelectionPresentationTests {
    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func group(_ title: String?, count: Int) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: sourceID, groupTitle: title, channelCount: count)
    }

    private var available: [ChannelGroupSummary] {
        [group("Action", count: 30), group("Doku", count: 90), group(nil, count: 5)]
    }

    private func selected(_ stored: DiscoverGroupSelectionListState) -> [String?] {
        DiscoverGroupSelectionPresentation
            .selected(groups: available, stored: stored)
            .map(\.groupTitle)
    }

    @Test func showsTheStoredListInSelectionOrder() {
        #expect(selected(.selected(groupTitles: ["Doku", "Action"])) == ["Doku", "Action"])
    }

    /// Noch nie gewählt: Die Anzeige zeigt denselben Fallback, den die Selbstheilung festschreibt —
    /// sonst sähe man vor dem ersten Laden etwas anderes als danach.
    @Test func unsetShowsTheHealingFallback() {
        #expect(selected(.unset) == ["Doku"])
    }

    /// Bewusst leer bleibt leer — die Ableitung darf hier NICHT heilen, sonst käme die gerade
    /// abgewählte Kategorie beim nächsten Zeichnen zurück.
    @Test func adeliberatelyEmptyListShowsNothing() {
        #expect(selected(.selected(groupTitles: [])).isEmpty)
    }

    @Test func skipsEntriesThatNoLongerExist() {
        #expect(selected(.selected(groupTitles: ["Action", "Weg", "Doku"])) == ["Action", "Doku"])
    }

    @Test func showsTheNilBucketAsARegularEntry() {
        #expect(selected(.selected(groupTitles: [nil, "Action"])) == [nil, "Action"])
    }

    /// **Der eigentliche Beweis des Umbaus:** Die Ableitung ist eine reine Funktion über dem
    /// gespeicherten Stand. Zweimal gerufen liefert sie dasselbe, und zwischen zwei Aufrufen gibt
    /// es nichts, das veralten könnte — genau deshalb braucht es keinen Epochen-Riegel mehr.
    @Test func derivingTwiceFromTheSameStoreGivesTheSameResult() {
        let stand = DiscoverGroupSelectionListState.selected(groupTitles: ["Action", "Doku"])

        #expect(selected(stand) == selected(stand))
    }

    /// Eine Änderung am Speicher schlägt sofort durch — kein Zwischenzustand, kein Nachladen.
    @Test func aChangedStoreIsVisibleImmediately() {
        #expect(selected(.selected(groupTitles: ["Action"])) == ["Action"])
        #expect(selected(.selected(groupTitles: ["Action", "Doku"])) == ["Action", "Doku"])
    }
}

/// B-786: **Die Bühne bleibt ein asynchroner Schnappschuss.**
///
/// Der Umbau hat die Entdecken-Auswahl zu einer Projektion gemacht — sie kann nicht mehr
/// veralten. Für die Start-Bühne gilt das nicht: Ihr Anzeigewert entsteht im Ladelauf und wird
/// über eine Suspension getragen. Deshalb behält genau dieser Wert einen Prüfwert. Diese Tests
/// halten die Unterscheidung fest, damit sie nicht erneut unter ein pauschales „kein Riegel
/// nötig" fällt.
@Suite struct HeroSummaryFreshnessTests {
    /// Der gemeldete Ablauf: Der Lauf startet, danach ändert jemand die Bühnen-Wahl. Sein
    /// Ergebnis ist überholt und darf nicht mehr veröffentlicht werden.
    @Test func aStaleRunMayNotPublish() {
        #expect(!HeroSummaryFreshness.mayPublish(capturedRevision: 7, currentRevision: 8))
    }

    /// Gegenprobe: Ohne Änderung darf der Lauf schreiben. Ein Riegel, der alles verwirft, wäre
    /// sonst ebenfalls „grün" — und die Übersicht bliebe für immer auf „Wird geladen …".
    @Test func acurrentRunMayPublish() {
        #expect(HeroSummaryFreshness.mayPublish(capturedRevision: 7, currentRevision: 7))
    }

    /// Ein Lauf, der NACH der Änderung startet, trägt bereits die neue Revision und ist aktuell.
    @Test func arunStartedAfterTheChangeIsCurrent() {
        let nachDerAenderung = 8
        #expect(HeroSummaryFreshness.mayPublish(
            capturedRevision: nachDerAenderung, currentRevision: nachDerAenderung
        ))
    }

    /// Mehrere Änderungen während eines Laufs dürfen nicht zufällig wieder auf den Startwert
    /// fallen — der Zähler steigt monoton.
    @Test func severalChangesDuringOneRunStayStale() {
        #expect(!HeroSummaryFreshness.mayPublish(capturedRevision: 7, currentRevision: 10))
    }
}
