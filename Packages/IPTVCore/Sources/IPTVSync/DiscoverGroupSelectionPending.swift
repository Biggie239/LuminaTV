import Foundation

/// Ob ein noch nicht in `@Query` angekommener Tipp weiter die Anzeige bestimmt.
///
/// Nach einem lokalen Speichern bleibt der Tipp sichtbar, bis die Quelle denselben Stand zeigt.
/// Weicht die Quelle vom Stand *vor* dem Tipp ab, ohne dem Tipp zu entsprechen, hat ein
/// Cloud-Import gewonnen — der Tipp darf ihn nicht überdecken.
public enum DiscoverGroupSelectionPending {
    public static func displayed(
        pending: [String?]?,
        query: DiscoverGroupSelectionListState,
        baseline: DiscoverGroupSelectionListState
    ) -> DiscoverGroupSelectionListState {
        guard let pending else { return query }
        if shouldYield(pending: pending, query: query, baseline: baseline) {
            return query
        }
        return .selected(groupTitles: pending)
    }

    public static func shouldYield(
        pending: [String?],
        query: DiscoverGroupSelectionListState,
        baseline: DiscoverGroupSelectionListState
    ) -> Bool {
        if query == .selected(groupTitles: pending) { return true }
        return query != baseline
    }
}
