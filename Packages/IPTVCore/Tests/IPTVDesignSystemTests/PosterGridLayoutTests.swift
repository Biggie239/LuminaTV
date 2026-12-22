import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// B-898 R2: Das Poster-Raster am Raster (Plan 4.2/4.3). Rand 20 statt 18, Spaltenzahlen wie heute
/// (3 · 4 · 6 · 6), Apple TV 7 Spalten; Karten, Abstände und Ränder füllen die Fensterbreite.
@Suite("Leinwand — Poster-Raster (PosterGridLayout)")
struct PosterGridLayoutTests {
    private static let widths: [CGFloat] = [
        375, 393, 402, 430, 440, 626, 744, 768, 820, 834, 1024, 1112, 1180, 1194, 1210, 1366, 1376
    ]

    @Test("Rand 20 auf dem iPhone, 32 ab Klasse M, 80 auf dem Apple TV")
    func edgePadding() {
        #expect(PosterGridLayout(windowWidth: 393).edgePadding == 20)
        #expect(PosterGridLayout(windowWidth: 626).edgePadding == 32)
        #expect(PosterGridLayout(windowWidth: 1180).edgePadding == 32)
        #expect(PosterGridLayout(windowWidth: 1920, isTV: true).edgePadding == 80)
    }

    @Test("Spaltenzahlen wie heute: 3, 4, 6, 6; Apple TV 7")
    func columnCounts() {
        #expect(PosterGridLayout(windowWidth: 393).columns == 3)
        #expect(PosterGridLayout(windowWidth: 519).columns == 3)
        #expect(PosterGridLayout(windowWidth: 520).columns == 4)
        #expect(PosterGridLayout(windowWidth: 779).columns == 4)
        #expect(PosterGridLayout(windowWidth: 780).columns == 6)
        #expect(PosterGridLayout(windowWidth: 1180).columns == 6)
        #expect(PosterGridLayout(windowWidth: 1920, isTV: true).columns == 7)
    }

    @Test("Karten plus Abstände plus Ränder ergeben die Fensterbreite")
    func cardsFillTheWindow() {
        for width in Self.widths {
            let layout = PosterGridLayout(windowWidth: width)
            let total = CGFloat(layout.columns) * layout.cardSize.width
                + CGFloat(layout.columns - 1) * layout.spacing + 2 * layout.edgePadding
            #expect(abs(total - width) < 0.01, "Breite \(width)")
        }
        let tv = PosterGridLayout(windowWidth: 1920, isTV: true)
        let tvTotal = 7 * tv.cardSize.width + 6 * tv.spacing + 2 * tv.edgePadding
        #expect(abs(tvTotal - 1920) < 0.01)
    }

    @Test("Plakate sind 2:3")
    func postersAreTwoToThree() {
        for width in Self.widths {
            let size = PosterGridLayout(windowWidth: width).cardSize
            #expect(abs(size.height - size.width * 1.5) < 0.0001, "Breite \(width)")
        }
    }

    @Test("Die Spaltenliste hat so viele Einträge wie Spalten")
    func gridItemsMatchColumns() {
        for width in [393, 626, 1180] as [CGFloat] {
            let layout = PosterGridLayout(windowWidth: width)
            #expect(layout.gridItems.count == layout.columns)
        }
    }

    @Test("Maße aus dem Plan: iPhone 393 ergibt rund 109,7 × 164,5, Apple TV rund 217,1 × 325,7")
    func planExamples() {
        let phone = PosterGridLayout(windowWidth: 393).cardSize
        #expect(abs(phone.width - 109.67) < 0.01)
        #expect(abs(phone.height - 164.5) < 0.01)
        let tv = PosterGridLayout(windowWidth: 1920, isTV: true).cardSize
        #expect(abs(tv.width - 217.14) < 0.01)
        #expect(abs(tv.height - 325.71) < 0.01)
    }

    @Test("Apple TV: Spur 64 rechts ergibt Karten von 208 × 312, ohne Spur 217 × 326 (B-898 R7e, N4)")
    func tvReservedLane() {
        let lane = AlphabetRailMetrics(windowWidth: 1_920, isTV: true).reservedLane
        #expect(lane == 64)
        let withLane = PosterGridLayout(windowWidth: 1_920, isTV: true, trailingReserve: lane)
        #expect(abs(withLane.cardSize.width - 208) < 0.01)
        #expect(abs(withLane.cardSize.height - 312) < 0.01)
        let without = PosterGridLayout(windowWidth: 1_920, isTV: true)
        #expect(abs(without.cardSize.width - 1_520.0 / 7) < 0.01)
        #expect(abs(without.cardSize.height - 326) < 0.5)
        // Die Karten der Raster entsprechen den Start-Reihen (208 × 312).
        let rail = GridMetrics(windowWidth: 1_920, isTV: true).posterRailCardSize
        #expect(abs(withLane.cardSize.width - rail.width) < 0.01)
    }

    @Test("Karten, Abstände, Ränder und Spur ergeben die Fensterbreite; Karten enden vor der Spur")
    func tvLaneFillsTheWindow() {
        let layout = PosterGridLayout(windowWidth: 1_920, isTV: true, trailingReserve: 64)
        let total = 7 * layout.cardSize.width + 6 * layout.spacing + layout.edgePadding + layout.trailingPadding
        #expect(abs(total - 1_920) < 0.01)
        #expect(abs(layout.trailingPadding - 144) < 0.001) // Rand 80 plus Spur 64
        // Die Spur wirkt nicht auf Rand, Abstand und Spaltenzahl.
        #expect(layout.edgePadding == 80 && layout.spacing == 40 && layout.columns == 7)
    }

    @Test("Ohne Spur ändert sich nichts: iPhone und iPad rechnen wie zuvor")
    func noLaneKeepsTheOldMath() {
        for width in Self.widths {
            let plain = PosterGridLayout(windowWidth: width)
            #expect(plain.trailingReserve == 0 && plain.trailingPadding == plain.edgePadding)
            #expect(plain.cardSize == plain.metrics.posterGridCardSize, "Breite \(width)")
        }
    }

    @Test("Eine negative Spur zählt als keine")
    func negativeLaneIsIgnored() {
        #expect(PosterGridLayout(windowWidth: 1_920, isTV: true, trailingReserve: -10).trailingReserve == 0)
    }
}
