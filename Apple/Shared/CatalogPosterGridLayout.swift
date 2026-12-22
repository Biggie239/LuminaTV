import CoreGraphics
import IPTVDesignSystem
import SwiftUI

#if os(iOS)
/// B-815 P1: Spaltenzahl für Poster-Raster nach **verfügbarer Fensterbreite**, nicht nach Idiom.
///
/// B-898 R2: Die Rechnung liegt im Paket (`PosterGridLayout` über `GridMetrics`, Plan 4.2/4.3);
/// dieser Typ ist nur noch der iOS-Zugang dazu. Rand 20 (Klasse S) beziehungsweise 32, Kartenabstand
/// 12 beziehungsweise 16, Spaltenzahlen wie bisher:
///
/// - schmal (Phone / Split ~⅓): 3 Spalten — CINÉ-Vertrag unverändert
/// - Duo-Innen-Proxy / schmales iPad (~626 pt): 4 Spalten (gerade)
/// - breites regular: 6 Spalten (gerade)
enum CatalogPosterGridLayout {
    static func layout(for totalWidth: CGFloat) -> PosterGridLayout {
        PosterGridLayout(windowWidth: totalWidth)
    }

    static func columnsCount(for totalWidth: CGFloat) -> Int {
        layout(for: totalWidth).columns
    }

    static func columns(for totalWidth: CGFloat) -> [GridItem] {
        layout(for: totalWidth).gridItems
    }

    /// Plakatgröße im Raster, **ungerundet** (Plan 4.3): Karten, Abstände und Ränder füllen die
    /// Fensterbreite genau. Die Untergrenze von 80 pt schützt nur vor einer noch ungemessenen Breite.
    static func cardSize(for totalWidth: CGFloat) -> CGSize {
        let width = max(layout(for: totalWidth).cardSize.width, 80)
        return CGSize(width: width, height: width * 3 / 2)
    }
}
#endif
