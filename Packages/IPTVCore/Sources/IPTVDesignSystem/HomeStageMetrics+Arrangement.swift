import CoreGraphics
import SwiftUI

extension HomeStageMetrics {
    /// **Welcher Aufbau gilt auf iPhone und iPad?** Nach aufgelöstem Stil, Fensterbreite und Fensterform — ohne Geräteabfrage und ohne Größenklasse (B-898 R3b, Nutzerentscheid 2026-11-22
    /// Punkt 3). Dieselbe Denkweise wie `DetailStageMetrics.arrangement`. Als Rechentest festgenagelt
    /// (`HomeStageArrangementTests`):
    ///
    /// | Stil | Breite | Fenster | Aufbau |
    /// |---|---|---|---|
    /// | Szenenbild | jede | jedes | `scene` |
    /// | Plakat | unter 520 | hoch | `poster` |
    /// | Plakat | unter 520 | breiter als hoch | `scene` (wie im iPhone-Querformat) |
    /// | Plakat | ab 520 | jedes | `split` |
    ///
    /// Ob die Zweiteilung bei der Schriftgröße Platz hat, entscheidet der Initialisierer der Maße; sonst zeichnet er
    /// `poster`. Unter „Automatisch“ kommen nur die Zeilen 1, 2 und 4 vor: Dort ist ein breites Fenster immer
    /// schon Szenenbild.
    ///
    /// **Normales iPhone (`isPlainPhone`):** Es behält sein früheres Ergebnis — Plakat ist
    /// hochkant das volle Plakat (jede Breite, jede Schrift), breiter als hoch das Szenenbild (auch die
    /// breite Größenklasse, Max quer). Die Zweiteilung gibt es dort nie. Duo und iPad folgen der Tabelle.
    /// Die Geräteklasse kommt als Wert herein (aus `ArtworkPresentation.Context`); die Rechnung fragt kein Gerät.
    public static func arrangement(
        style: ArtworkPresentationStyle,
        windowWidth: CGFloat,
        windowShape: WindowShape,
        isPlainPhone: Bool
    ) -> Arrangement {
        guard style == .poster else { return .scene }
        if isPlainPhone { return windowShape == .wide ? .scene : .poster }
        if GridMetrics(windowWidth: windowWidth).widthClass == .s {
            return windowShape == .wide ? .scene : .poster
        }
        return .split
    }

    /// **Die Adresse des Gegenbildes einer Folie** (B-898 R3b): Unter „Automatisch“ zeigt dasselbe Fenster nach
    /// dem Drehen die andere Darstellung. Hier steht, welche Adresse es dann bestellt — aus `imageRequest` der
    /// Maße des **anderen Aufbaus**, nie von Hand gebaut (Lehre aus #738). Im Szenenbild (breites Fenster)
    /// ist das Gegenstück das Plakat im hohen Fenster, sonst das Szenenbild. `nil`, wenn das Gegenbild dieselbe
    /// Adresse wie das gezeigte hat oder keine.
    public func counterpartImageURLString(
        for item: CatalogItem, isUnavailable: (String) -> Bool = { _ in false }
    ) -> String? {
        let width = grid.windowWidth
        let other = HomeStageMetrics(
            arrangement: arrangement == .scene
                ? Self.arrangement(
                    style: .poster, windowWidth: width, windowShape: .tall,
                    isPlainPhone: false // „Automatisch“ gibt es auf einem normalen iPhone nicht
                )
                : .scene,
            windowWidth: width, visibleHeight: visibleHeight, topInset: topInset, bottomInset: bottomInset,
            leadingInset: leadingInset, trailingInset: trailingInset, dynamicTypeSize: dynamicTypeSize
        )
        guard let counterpart = other.imageRequest(for: item, isUnavailable: isUnavailable),
              counterpart.urlString != imageRequest(for: item, isUnavailable: isUnavailable)?.urlString
        else { return nil }
        return counterpart.urlString
    }
}
