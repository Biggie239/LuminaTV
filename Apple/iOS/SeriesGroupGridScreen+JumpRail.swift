import SwiftUI
import IPTVDesignSystem

/// iOS-Einbindung der A–Z-Sprungleiste im Serien-Verzeichnis (B-745) — Zwilling der Filme-Fassung,
/// Begründung dort.
extension SeriesGroupGridScreen {
    /// Ob die Leiste gerade erscheint. Sie liegt in der rechten Randspalte des Rasters und nimmt den Karten nichts
    /// weg: Kartengröße, Spalten und beide Ränder sind mit und ohne Leiste gleich (B-898 R7c, Befund 5).
    var isJumpRailVisible: Bool {
        sort == .nameAsc && AlphabetJumpRailVisibility.isVisible(
            totalCount: channelCount,
            letterCount: jumpWindow.letters.count,
            usesAccessibilityTextSize: dynamicTypeSize.isAccessibilitySize
        )
    }

    @ViewBuilder
    func jumpRailOverlay(windowWidth: CGFloat) -> some View {
        if isJumpRailVisible {
            let metrics = AlphabetRailMetrics(windowWidth: windowWidth)
            AlphabetJumpRail(letters: jumpWindow.letters, metrics: metrics) { letter in
                jump(to: letter)
            }
            // Nur Debug (`DesignMeasure`): Messmarke für den gehosteten Rastertest (die Leiste selbst).
            .designMeasured("jump-rail")
            .padding(.trailing, metrics.trailingInset)
        }
    }
}
