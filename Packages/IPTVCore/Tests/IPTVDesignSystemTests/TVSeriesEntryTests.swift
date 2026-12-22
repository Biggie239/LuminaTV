import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite("Einstieg der Serien-Detailseite auf dem Apple TV (B-898 R6b)")
struct TVSeriesEntryTests {
    private let visible = ["a", "b", "c"]

    @Test("Ohne bevorzugte Folge gilt der normale Einstieg (auch Top Shelf)")
    func topWithoutPreferredEpisode() {
        #expect(TVSeriesEntry.resolve(preferredEpisodeID: nil, visibleEpisodeIDs: visible) == .top)
    }

    @Test("Eine bevorzugte Folge in der gezeigten Staffel bekommt den Fokus")
    func focusOnVisibleEpisode() {
        let entry = TVSeriesEntry.resolve(preferredEpisodeID: "b", visibleEpisodeIDs: visible)
        #expect(entry == .focusOnEpisode(id: "b"))
        #expect(entry.focusedEpisodeID == "b")
    }

    @Test("Eine Folge, die die Liste nicht zeigt (veralteter Eintrag), fällt auf den normalen Einstieg zurück")
    func staleEntryFallsBackToTop() {
        #expect(TVSeriesEntry.resolve(preferredEpisodeID: "x", visibleEpisodeIDs: visible) == .top)
        #expect(TVSeriesEntry.resolve(preferredEpisodeID: "a", visibleEpisodeIDs: [String]()) == .top)
    }

    @Test("Auch tief in der Staffel (Folge 60 von 120) bekommt die Folge den Fokus")
    func deepEpisode() {
        let ids = (1...120).map { "e\($0)" }
        #expect(TVSeriesEntry.resolve(preferredEpisodeID: "e60", visibleEpisodeIDs: ids) == .focusOnEpisode(id: "e60"))
    }

    @Test("Von „unten gestartet“ bis zur ersten Rückkehr: Die Bühne wird von Anfang an zurückgeholt")
    func firstReturnToTheStageScrollsBack() {
        // Der Anker bekommt `startsBelowStage` nie gesetzt (Vorgabe `false`): Der Fokus begann auf der Folge, hat die
        // Bühne also noch nie verlassen, und die Rückholung gilt trotzdem.
        let keeps = TVStageScrollDecision.keepsStageAtTop(startsBelowStage: false, hasLeftStage: false)
        #expect(keeps)
        // Erste Rückkehr: Seite steht unter der Bühne, Fokus erreicht die Knopfreihe → animiert nach oben.
        #expect(TVStageScrollDecision.shouldScrollBackAnimated(isAtTop: false, keepsStageAtTop: keeps))
        // Hochgerückt durch das System mit Fokus in der Bühne → Sofort-Sprung.
        #expect(TVStageScrollDecision.shouldSnapInstantly(minY: -200, hasFocus: true, isReturningToTop: false, keepsStageAtTop: keeps))
        // Während der Fokus noch auf der Folge liegt (nicht in der Bühne), springt nichts.
        #expect(!TVStageScrollDecision.shouldSnapInstantly(minY: -900, hasFocus: false, isReturningToTop: false, keepsStageAtTop: keeps))
        // Der bisherige Sonderfall (unter die Bühne scrollen, Fokus beginnt oben) hatte die Sperre; sie bleibt im Anker.
        #expect(!TVStageScrollDecision.keepsStageAtTop(startsBelowStage: true, hasLeftStage: false))
    }
}
