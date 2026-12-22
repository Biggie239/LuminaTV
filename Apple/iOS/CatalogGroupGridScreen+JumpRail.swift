import SwiftUI
import IPTVDesignSystem

/// iOS-Einbindung der A–Z-Sprungleiste (B-745) — Gegenstück zu `tvJumpRailOverlay` in
/// `Apple/tvOS/CatalogGroupGridScreen+TVLayout.swift`. Die Mechanik darunter ist dieselbe
/// (`+Jump.swift`); hier steht nur, wann und wie die Leiste am Rand erscheint.
extension CatalogGroupGridScreen {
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
