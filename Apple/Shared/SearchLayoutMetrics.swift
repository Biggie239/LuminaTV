import SwiftUI
import IPTVDesignSystem

struct SearchLayoutMetrics: Sendable {
    let horizontalInset: CGFloat
    let recentRowMinimumHeight: CGFloat
    let liveRowMinimumHeight: CGFloat
    let bottomSpacing: CGFloat
    let sectionSpacing: CGFloat
    let removeButtonSize: CGFloat
    /// Eckenradius der Verlaufsfläche. iPhone und iPad: Kartenradius der Skala; Apple TV bleibt auf dem Wert vor R7d
    /// (12): Dort gehört die Geometrie zu R7e, R7d übernimmt auf dem Apple TV nur die Schriftrollen.
    let recentCardRadius: CGFloat
    /// Fester Platz des Uhrsymbols im Verlauf. iPhone und iPad: natürliche Breite (`nil`); Apple TV unverändert 17.
    let recentIconSlot: CGFloat?

    /// Dieselben Maße mit einem Rand aus der Fensterbreite (B-898 R7d): Verlauf und Live-Zeilen stehen auf der
    /// Randlinie des Rasters (`GridMetrics.margin`), nie auf der der Size Class.
    func withHorizontalInset(_ inset: CGFloat) -> SearchLayoutMetrics {
        SearchLayoutMetrics(
            horizontalInset: inset, recentRowMinimumHeight: recentRowMinimumHeight,
            liveRowMinimumHeight: liveRowMinimumHeight,
            bottomSpacing: bottomSpacing, sectionSpacing: sectionSpacing, removeButtonSize: removeButtonSize,
            recentCardRadius: recentCardRadius, recentIconSlot: recentIconSlot
        )
    }

    static let compact = SearchLayoutMetrics(
        horizontalInset: 20,
        recentRowMinimumHeight: 48,
        liveRowMinimumHeight: 72,
        bottomSpacing: 32,
        sectionSpacing: 16,
        removeButtonSize: 44,
        recentCardRadius: Radius.touch.card,
        recentIconSlot: nil
    )

    static let regular = SearchLayoutMetrics(
        horizontalInset: 32,
        recentRowMinimumHeight: 56,
        liveRowMinimumHeight: 72,
        bottomSpacing: 48,
        sectionSpacing: 16,
        removeButtonSize: 44,
        recentCardRadius: Radius.touch.card,
        recentIconSlot: nil
    )

    static let television = SearchLayoutMetrics(
        horizontalInset: 80,
        recentRowMinimumHeight: 72,
        liveRowMinimumHeight: 92,
        bottomSpacing: 64,
        sectionSpacing: 16,
        removeButtonSize: 60,
        // Benannte Ausnahme: Wert vor R7d, nicht auf der tvOS-Skala (Radius 16); folgt mit R7e.
        recentCardRadius: 12,
        recentIconSlot: 17
    )
}
