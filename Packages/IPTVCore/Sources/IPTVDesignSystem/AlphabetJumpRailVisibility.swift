import Foundation

/// **Wann die A–Z-Sprungleiste erscheint** (B-745) — der Produktentscheid als prüfbare Regel statt
/// als nackte Zahl in einer Ansicht.
///
/// **Nutzerentscheid 2026-08-27:** Die Leiste erscheint erst ab einer Mindestgröße der Liste, dann
/// dauerhaft. Begründung: In einer Kategorie mit dreißig Filmen ist Scrollen schneller als Zielen,
/// und die Leiste kostet auf dem Telefon dauerhaft Rasterbreite. Der bewusst in Kauf genommene
/// Preis: Ihr Erscheinen und Verschwinden wirkt für Nutzer zunächst erklärungsbedürftig.
///
/// **Warum 200.** Bei drei Spalten sind das rund 67 Rasterzeilen — mehr, als man in einem Rutsch
/// überblättert. Darunter ist die Leiste Zierrat. Die Zahl ist eine Design-Setzung, keine Messung;
/// sie steht hier an EINER Stelle, damit ein Ändern eine Zeile kostet und nicht eine Suche.
public enum AlphabetJumpRailVisibility {
    /// Ab so vielen Einträgen lohnt die Leiste.
    public static let minimumEntries = 200

    /// Ist ein bekannter Gesamtzähler nötig? Ja — ohne ihn ist die Schwelle nicht entscheidbar.
    ///
    /// Die Leiste bleibt außerdem aus, wenn der Index weniger als zwei Sprungpunkte hat (mit einem
    /// einzigen Buchstaben springt sie nirgendwohin) und wenn der Nutzer eine der
    /// Barrierefreiheits-Schriftgrößen eingestellt hat. Letzteres folgt dem Systemverhalten: Bei
    /// diesen Graden weicht auch der Index der System-Listen einem einzelnen Bedienelement für
    /// VoiceOver (Nutzerentscheid „wie das System es macht").
    public static func isVisible(
        totalCount: Int?,
        letterCount: Int,
        usesAccessibilityTextSize: Bool
    ) -> Bool {
        guard !usesAccessibilityTextSize else { return false }
        guard letterCount > 1 else { return false }
        guard let totalCount, totalCount >= minimumEntries else { return false }
        return true
    }
}
