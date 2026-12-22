import SwiftUI

/// Maße und Farben der **Navigationszeile der Einstellungen** (B-898 R10a-1, Zeilensprache): dieselbe Zeile in
/// „Mehr“ und in der Einstellungs-Übersicht. Reine Zahlen von der Abstandsskala (`Spacing`) und den Radien
/// (`Radius`), damit die Ansichten keine freien Maße tragen und ein Test die Skala festhält.
///
/// **Symbolfeld statt Farbkachel (Nutzerentscheid N1, 2026-12-05):** Das Symbol steht in Text primär auf Fläche 2.
/// Die neun warmen Kachelfarben (B-837) sind abgelöst — Farbe ist in der Leinwand-Sprache dem Akzent und dem
/// Zustand vorbehalten, ein Seitenton ist weder das eine noch das andere. Die Zeile bleibt auch ohne Farbe
/// unterscheidbar: Jede trägt Symbol und Titel.
public enum SettingsRowMetrics {
    /// Seite des Symbolfelds bei Standardschrift (die Ansicht skaliert sie mit Dynamic Type).
    public static let symbolFieldSide: CGFloat = Spacing.s32
    /// Eckenradius des Symbolfelds: kleines Vorschaubild (`Radius.medium`, 8).
    /// Touch-Skala wie `minimumHeight`: Die Zeile gibt es nur auf iPhone und iPad.
    public static let symbolFieldRadius: CGFloat = Radius.touch.medium

    /// Symbolfeld zu Text: 12.
    public static let symbolToText: CGFloat = Spacing.s12
    /// Mindestabstand zwischen Titel und Kurzwert bzw. Chevron: 8.
    public static let titleToTrailing: CGFloat = Spacing.s8
    /// Titel zu Untertitel bzw. Kurzwert, wenn sie untereinander stehen: 4.
    public static let titleToDetail: CGFloat = Spacing.s4

    /// Mindesthöhe der Zeile ohne Untertitel: die Mindest-Bedienfläche (`ControlMetrics.minTarget`), 44.
    public static let minimumHeight: CGFloat = ControlMetrics.phone.minTarget.height
    /// Mindesthöhe der Zeile mit Untertitel: 60 (Annahme A1: bleibt wie bisher). Nicht auf der Abstandsskala —
    /// eine Zeile aus zwei Textzeilen plus Innenraum, die mit der Schrift wächst.
    public static let minimumHeightWithSubtitle: CGFloat = 60 // raster-ausnahme: Annahme A1 des R10a-Plans, Zeilenhöhe bleibt

    /// Alle Abstände dieser Zeile (ohne die Zeilenhöhen); ein Test hält sie auf der Skala.
    public static let spacings: [CGFloat] = [symbolFieldSide, symbolToText, titleToTrailing, titleToDetail]

    // MARK: - Farben

    /// Fläche des Symbolfelds: Fläche 2 (Platzhalter, Kreise).
    public static func symbolFieldFill(for scheme: ColorScheme) -> Color {
        DesignTokens.surface2(for: scheme)
    }

    /// Symbol auf dem Feld: Text primär.
    public static func symbolForeground(for scheme: ColorScheme) -> Color {
        DesignTokens.primaryText(for: scheme)
    }
}
