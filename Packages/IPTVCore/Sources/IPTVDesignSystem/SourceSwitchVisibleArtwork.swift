import CoreGraphics
import Foundation

/// Berechnet, wie viele Karten für die erste sichtbare Breite vorgewärmt werden müssen.
/// `ceil` nimmt die angeschnittene letzte Karte bewusst mit (B-710).
public enum SourceSwitchVisibleArtwork {
    public static func count(
        containerWidth: CGFloat,
        cardWidth: CGFloat,
        spacing: CGFloat
    ) -> Int {
        guard containerWidth > 0, cardWidth > 0 else { return 0 }
        let stride = cardWidth + max(0, spacing)
        return max(1, Int(ceil((containerWidth + max(0, spacing)) / stride)))
    }

    /// Zählt Rails, deren Oberkante in der ersten Bildschirmhöhe liegt.
    /// `ceil` nimmt eine angeschnittene Rail mit — analog zur Breitenregel.
    public static func railCount(
        viewportHeight: CGFloat,
        heroHeight: CGFloat,
        railStride: CGFloat
    ) -> Int {
        guard viewportHeight > 0, railStride > 0 else { return 0 }
        let remaining = viewportHeight - max(0, heroHeight)
        guard remaining > 0 else { return 0 }
        return Int(ceil(remaining / railStride))
    }
}
