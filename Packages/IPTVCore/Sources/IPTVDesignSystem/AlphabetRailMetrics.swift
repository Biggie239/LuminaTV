import CoreGraphics

/// Maße der A–Z-Sprungleiste (B-898 R7c, Plan 8): reine Rechnung ohne Rendering.
///
/// **iPhone und iPad:** Die Leiste sitzt **in der rechten Randspalte** des Rasters, nicht in einer eigenen
/// Randspur. Karten sind mit und ohne Leiste gleich groß, der Rand bleibt links wie rechts gleich (Plan 4). Die
/// Spalte ist so breit wie der Rand, höchstens 24 (Klasse S: 20, ab M: 24 mittig im 32-pt-Rand).
///
/// **Benannte Rasterausnahme:** Die Buchstaben tragen eine feste Schrift (kein Dynamic Type) nach Vorbild des
/// System-Index. Bei Bedienungshilfe-Schriftgrößen erscheint die Leiste gar nicht (`AlphabetJumpRailVisibility`).
///
/// **Apple TV** (B-898 R7e): 52 × 32, Schrift 25 (Mindestgröße der Plattform). Film- und Serien-Raster reservieren
/// rechts immer eine Spur von 64 (`reservedLane`, N4); die Leiste sitzt am rechten Außenrand (Rand 80) in dieser
/// Spur. Das Fokusziel unter 64 pt Höhe ist eine benannte Ausnahme, weil 27 Ziele sonst nicht in 960 pt passen.
public struct AlphabetRailMetrics: Equatable, Sendable {
    public let grid: GridMetrics
    public let isTV: Bool

    public init(windowWidth: CGFloat, isTV: Bool = false) {
        self.grid = GridMetrics(windowWidth: windowWidth, isTV: isTV)
        self.isTV = isTV
    }

    /// Höchstens so viele Sprungziele: „#" und A bis Z.
    public static let maximumLetterCount = 27

    /// Breite der Leiste. iPhone/iPad: so breit wie der Rand, höchstens 24.
    public var width: CGFloat { isTV ? 52 : min(grid.margin, 24) }

    /// Abstand der Leiste zur Fensterkante: Sie steht mittig in der Randspalte.
    public var trailingInset: CGFloat { isTV ? 0 : (grid.margin - width) / 2 }

    /// Reservierte Spur rechts neben den Karten des Rasters: nur Apple TV (64), sonst 0 (die Leiste sitzt im Rand).
    public var reservedLane: CGFloat { isTV ? 64 : 0 }

    /// Höhe einer Zeile, zugleich Zielhöhe eines Buchstabens (Sprungleiste ohne Zwischenabstand).
    public var rowHeight: CGFloat { isTV ? 32 : 16 }

    /// Schriftgröße der Buchstaben (fest, benannte Ausnahme).
    public var fontSize: CGFloat { isTV ? 25 : 10 }

    /// Gesamthöhe für `letterCount` Buchstaben.
    public func height(letterCount: Int) -> CGFloat {
        CGFloat(max(letterCount, 0)) * rowHeight
    }

    /// Index des Buchstabens an der Höhe `y` innerhalb der Leiste, auf den gültigen Bereich begrenzt.
    public func letterIndex(atY y: CGFloat, letterCount: Int) -> Int {
        guard letterCount > 0 else { return 0 }
        return min(max(Int(y / rowHeight), 0), letterCount - 1)
    }
}
