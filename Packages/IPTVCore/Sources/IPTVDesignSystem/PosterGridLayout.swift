import SwiftUI

/// Das Poster-Raster am Raster der Leinwand-Sprache (B-898 R2, Plan 4.2/4.3): ganze Zahl Karten je
/// Breite, Rand 20 (S) / 32 (M bis XL) / 80 (Apple TV), Kartenabstand 12 / 16 / 40. Spaltenzahlen wie
/// bisher (B-815): 3 · 4 · 6 · 6 · 7. Reine Rechnung über `GridMetrics` — einmal je Fensterbreite,
/// nicht je Zelle.
///
/// Kartenbreite = (Fensterbreite − 2 × Rand − (n − 1) × Abstand) ÷ n, **ungerundet**: Mit
/// `GridItem(.flexible())` verteilt `LazyVGrid` den Platz genau so, Karten, Abstände und Ränder
/// füllen die Fensterbreite exakt.
///
/// **Reservierte Spur (B-898 R7e, N4):** Auf dem Apple TV steht rechts neben den Karten die A–Z-Sprungleiste. Das
/// Film- und das Serien-Raster reservieren dafür immer eine Spur (`AlphabetRailMetrics.reservedLane`), auch wenn die
/// Leiste gerade nicht erscheint, damit die Karten nicht springen. Die Karten rechnen mit
/// (Fensterbreite − 2 × Rand − Spur − (n − 1) × Abstand) ÷ n.
public struct PosterGridLayout: Equatable, Sendable {
    public let metrics: GridMetrics
    /// Zusätzliche Spur rechts neben den Karten, innerhalb des Rands (Apple TV: Sprungleiste); sonst 0.
    public let trailingReserve: CGFloat

    public init(windowWidth: CGFloat, isTV: Bool = false, trailingReserve: CGFloat = 0) {
        self.metrics = GridMetrics(windowWidth: windowWidth, isTV: isTV)
        self.trailingReserve = max(trailingReserve, 0)
    }

    /// Anzahl Spalten (ganze Karten je Zeile).
    public var columns: Int { metrics.posterGridColumns }
    /// Abstand zwischen Karten, waagerecht und zwischen den Zeilen.
    public var spacing: CGFloat { metrics.columnGap }
    /// Rand links und rechts.
    public var edgePadding: CGFloat { metrics.margin }
    /// Abstand der Karten zum rechten Fensterrand: Rand plus reservierte Spur.
    public var trailingPadding: CGFloat { metrics.margin + trailingReserve }
    /// Plakatgröße im Raster, ungerundet.
    public var cardSize: CGSize {
        let width = metrics.gridCardWidth(columns: columns, trailingReserve: trailingReserve)
        return CGSize(width: width, height: GridMetrics.height(forWidth: width, kind: .poster))
    }

    /// Spalten für `LazyVGrid`: flexibel mit festem Abstand — Karten füllen die Zeile.
    public var gridItems: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns)
    }
}
