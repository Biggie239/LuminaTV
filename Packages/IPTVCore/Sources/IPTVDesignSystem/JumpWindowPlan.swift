import Foundation

/// **Das Fenster, das ein Buchstaben-Sprung lädt** (B-724) — reine Rechnung, bewusst ohne
/// SwiftUI/SwiftData (Muster `AlphabetJumpIndex`).
///
/// **Warum das Fenster VOR dem Ziel beginnt.** Bis B-724 begann es genau am Sprungziel. Damit war
/// die oberste geladene Karte zugleich die Karte, die der Nutzer ansieht — und der Auslöser
/// „der Nutzer ist am oberen Rand angekommen, lade die Seite davor nach" traf zu, sofort nach
/// jedem Sprung. Die nachgeladene Seite schob den sichtbaren Ausschnitt nach oben, dort war wieder
/// eine oberste Karte, und das Spiel begann von vorn. Am Gerät sah das so aus: Der Sprung landete
/// fast immer am Listenanfang, und das Bild rutschte nach dem Sprung noch von allein weiter.
///
/// Ein besseres Signal löst das nicht, denn die Aussage war ja WAHR. Erst wenn das Fenster über
/// das Ziel hinausreicht, sind „oberster Rand" und „Sprungziel" wieder zwei verschiedene Orte —
/// und der Auslöser bekommt seine ursprüngliche Bedeutung zurück.
///
/// Preis: eine zusätzliche Katalogseite je Sprung, deterministisch. Dagegen kostete der Fehler bis
/// zu einer Seite je 150 Titel vor dem Ziel — ein Sprung auf „Z" in einem 50.000er-Katalog waren
/// über 300 Seiten. Regel 7 (gedeckelt, paginiert) ist damit besser eingehalten als vorher.
public enum JumpWindowPlan {
    /// Erste Position des Fensters, das ein Sprung auf `target` lädt — eine Seite davor, am
    /// Listenanfang geklemmt. Ein Sprung auf den ersten Buchstaben beginnt folglich bei `0` und
    /// lädt nichts davor nach (der Aufrufer schaltet das Rückwärts-Laden bei Fensterstart `0` ab).
    public static func windowStart(target: Int, pageSize: Int) -> Int {
        guard pageSize > 0 else { return max(0, target) }
        return max(0, target - pageSize)
    }

    /// Position der Ankerzeile innerhalb der geladenen Zeilen: die erste, deren Katalog-Offset
    /// nicht vor dem Ziel liegt.
    ///
    /// **Warum nicht einfach `target - windowStart`:** Zwischen Fensterstart und Ziel können
    /// Zeilen weggefiltert worden sein (Promo-Titel, `ChannelTitleFilter`). Die geladene Liste ist
    /// dann kürzer als der Offset-Abstand, und eine Differenz zeigte auf die falsche Karte. Die
    /// Offsets kommen deshalb aus der Liste, die der Ladepfad beim Holen mitgeschrieben hat.
    ///
    /// `nil`, wenn keine geladene Zeile das Ziel erreicht — dann sind ab dem Ziel alle Zeilen
    /// gefiltert oder das Fenster endet davor. Der Aufrufer lässt den Ausschnitt in diesem Fall am
    /// Fensteranfang stehen; ein entarteter, aber ehrlicher Zustand.
    public static func anchorIndex(absoluteOffsets: [Int], target: Int) -> Int? {
        absoluteOffsets.firstIndex { $0 >= target }
    }
}
