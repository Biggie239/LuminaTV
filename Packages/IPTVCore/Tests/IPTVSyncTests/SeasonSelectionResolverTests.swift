import Testing
@testable import IPTVSync

/// B-608: Die Staffel-Auswahl darf beim Wechsel der Serie nicht stehen bleiben.
@Suite struct SeasonSelectionResolverTests {
    /// Der eigentliche Fehlerfall: „Staffel 5" aus der vorherigen Serie, die neue hat zwei.
    @Test func staleSelectionFallsBackInsteadOfShowingAnEmptySeason() {
        let resolved = SeasonSelectionResolver.resolved(
            selected: "Staffel 5", available: ["Staffel 1", "Staffel 2"], initial: nil
        )
        #expect(resolved == "Staffel 1")
    }

    /// Eine gültige Auswahl bleibt — sonst würde jedes Neuladen den Nutzer beim Blättern
    /// zurückwerfen.
    @Test func validSelectionIsKept() {
        let resolved = SeasonSelectionResolver.resolved(
            selected: "Staffel 2", available: ["Staffel 1", "Staffel 2"], initial: "Staffel 1"
        )
        #expect(resolved == "Staffel 2")
    }

    /// Ohne Auswahl gewinnt die Weiterschauen-Vorauswahl (B-495).
    @Test func initialSelectionWinsWhenNothingIsSelected() {
        let resolved = SeasonSelectionResolver.resolved(
            selected: nil, available: ["Staffel 1", "Staffel 2", "Staffel 3"], initial: "Staffel 3"
        )
        #expect(resolved == "Staffel 3")
    }

    /// Auch die Weiterschauen-Vorauswahl kann veraltet sein — dann darf sie nicht gewinnen.
    @Test func staleInitialSelectionIsIgnoredToo() {
        let resolved = SeasonSelectionResolver.resolved(
            selected: nil, available: ["Staffel 1"], initial: "Staffel 9"
        )
        #expect(resolved == "Staffel 1")
    }

    /// Serien ohne Staffel-Marker zeigen eine flache Folgenliste — kein Label, keine Chips.
    @Test func noSeasonsMeansNoSelection() {
        #expect(SeasonSelectionResolver.resolved(
            selected: "Staffel 5", available: [], initial: "Staffel 1"
        ) == nil)
    }
}
