import Foundation
import Testing
@testable import IPTVPlayer_iOS

/// B-815 P1: Poster-Raster-Spalten folgen der Fensterbreite (gerade Zahlen ab Duo-Innen).
/// B-898 R2: Die Rechnung liegt im Paket (`PosterGridLayout`); dieser Zugang liefert Rand 20 (Klasse
/// S) beziehungsweise 32 und Kartenabstand 12 beziehungsweise 16 (Plan 4.2).
@Suite struct CatalogPosterGridLayoutHostedTests {
    @Test func phoneWidthKeepsThreeColumns() {
        #expect(CatalogPosterGridLayout.columnsCount(for: 390) == 3)
        #expect(CatalogPosterGridLayout.columnsCount(for: 519) == 3)
    }

    @Test func duoInnerProxyUsesFourColumns() {
        #expect(CatalogPosterGridLayout.columnsCount(for: 520) == 4)
        #expect(CatalogPosterGridLayout.columnsCount(for: 626) == 4)
        #expect(CatalogPosterGridLayout.columnsCount(for: 779) == 4)
    }

    @Test func wideRegularUsesSixColumns() {
        #expect(CatalogPosterGridLayout.columnsCount(for: 780) == 6)
        #expect(CatalogPosterGridLayout.columnsCount(for: 1024) == 6)
    }

    @Test func gridItemsMatchTheColumnCount() {
        for width: CGFloat in [393, 626, 1024] {
            #expect(CatalogPosterGridLayout.columns(for: width).count == CatalogPosterGridLayout.columnsCount(for: width))
        }
    }

    @Test func marginAndGapFollowTheWidthClass() {
        let phone = CatalogPosterGridLayout.layout(for: 393)
        #expect(phone.edgePadding == 20 && phone.spacing == 12)
        let pad = CatalogPosterGridLayout.layout(for: 626)
        #expect(pad.edgePadding == 32 && pad.spacing == 16)
    }

    @Test func cardSizeFillsTheRowWithoutGaps() {
        for width: CGFloat in [393, 626, 820, 1180] {
            let layout = CatalogPosterGridLayout.layout(for: width)
            let size = CatalogPosterGridLayout.cardSize(for: width)
            let columns = CGFloat(layout.columns)
            let total = columns * size.width + (columns - 1) * layout.spacing + 2 * layout.edgePadding
            #expect(abs(total - width) < 0.01, "Breite \(width)")
            // Ungerundet: Die Höhe folgt exakt aus dem Verhältnis 2:3 (Plan 4.3).
            #expect(abs(size.height - size.width * 1.5) < 0.0001, "Breite \(width)")
        }
    }
}
