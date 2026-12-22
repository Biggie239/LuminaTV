import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R10a-1: Maße und Farben der Navigationszeile der Einstellungen. Ersetzt `SettingsTileTintTests`
/// (B-837): Statt „weißes Symbol auf neun Kachelfarben“ gilt „Symbol in Text primär auf Fläche 2“.
@Suite struct SettingsRowMetricsTests {
    /// Jeder Abstand liegt auf der Abstandsskala. Die Zeilenhöhen sind keine Abstände: 44 ist die Mindest-Bedienfläche,
    /// 60 die Höhe mit Untertitel (Annahme A1).
    @Test func everySpacingIsOnTheScale() {
        for value in SettingsRowMetrics.spacings {
            #expect(Spacing.isOnScale(value), "\(value) liegt nicht auf der Abstandsskala")
        }
        #expect(SettingsRowMetrics.minimumHeight == ControlMetrics.phone.minTarget.height)
        #expect(SettingsRowMetrics.minimumHeightWithSubtitle > SettingsRowMetrics.minimumHeight)
    }

    @Test func theValuesAreTheDocumentedOnes() {
        #expect(SettingsRowMetrics.symbolFieldSide == 32)
        #expect(SettingsRowMetrics.symbolToText == 12)
        #expect(SettingsRowMetrics.titleToTrailing == 8)
        #expect(SettingsRowMetrics.titleToDetail == 4)
        #expect(SettingsRowMetrics.minimumHeight == 44)
        #expect(SettingsRowMetrics.minimumHeightWithSubtitle == 60)
    }

    /// Der Radius des Feldes ist ein Radius der Skala, kein freier Wert.
    @Test func theFieldRadiusIsOnTheRadiusScale() {
        #expect(Radius.current.all.contains(SettingsRowMetrics.symbolFieldRadius))
        #expect(SettingsRowMetrics.symbolFieldRadius == Radius.touch.medium)
    }

    /// Ersetzt `everyTileKeepsTheWhiteSymbolAtTheDocumentedContrast`: Das Symbol (Grafik, mindestens 3:1) erreicht
    /// auf seinem Feld in beiden Erscheinungsbildern sogar den Wert für Text (4,5:1).
    @Test(arguments: [ColorScheme.light, .dark])
    func theSymbolKeepsTextContrastOnItsField(scheme: ColorScheme) {
        let symbol = ContrastRGB(SettingsRowMetrics.symbolForeground(for: scheme))
        let field = ContrastRGB(SettingsRowMetrics.symbolFieldFill(for: scheme))
        let ratio = ContrastRGB.contrast(symbol, field)
        #expect(ratio >= 4.5, "\(scheme): \(ratio):1")
    }

    /// Ersetzt `theContrastFormulaMatchesAHandCalculatedReference`: von Hand nachgerechnete Referenz (Python,
    /// W3C-Formel), damit die Rechnung selbst nicht ungeprüft bleibt. Hell: #1C1814 auf #ECE8E2 = 14,46:1;
    /// dunkel: #F5EFE6 auf #3A332B = 10,88:1.
    @Test func theContrastMatchesHandCalculatedReferences() {
        let light = ContrastRGB.contrast(
            ContrastRGB(SettingsRowMetrics.symbolForeground(for: .light)),
            ContrastRGB(SettingsRowMetrics.symbolFieldFill(for: .light))
        )
        let dark = ContrastRGB.contrast(
            ContrastRGB(SettingsRowMetrics.symbolForeground(for: .dark)),
            ContrastRGB(SettingsRowMetrics.symbolFieldFill(for: .dark))
        )
        #expect(abs(light - 14.46) < 0.05, "hell \(light)")
        #expect(abs(dark - 10.88) < 0.05, "dunkel \(dark)")
    }

    /// Ersetzt `allNineTonesAreDistinct`: Das Feld hebt sich von der Zeilenfläche ab (sonst wäre es unsichtbar), und
    /// es gibt genau eine Feldfarbe je Erscheinungsbild — nicht mehr neun.
    @Test(arguments: [ColorScheme.light, .dark])
    func theFieldDiffersFromTheRowSurface(scheme: ColorScheme) {
        let field = ContrastRGB(SettingsRowMetrics.symbolFieldFill(for: scheme))
        let row = ContrastRGB(DesignTokens.elevatedBackground(for: scheme))
        #expect(field != row)
    }
}
