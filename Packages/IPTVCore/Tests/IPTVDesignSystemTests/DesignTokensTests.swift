import SwiftUI
import Testing
import UIKit
@testable import IPTVDesignSystem

/// B-898 (Leinwand-Sprache, Paket R1): prüft die Kern-Tokens gegen die Werte aus dem
/// Redesign-Plan und die Regeln dahinter. Die Kontrastpaarungen
/// und die Wärme-Regel stehen in `LeinwandContrastTests`. `Color` selbst hat
/// keine direkte RGBA-API — `UIColor(color).getRed(...)` ist auf iOS/tvOS (kein macOS-Target,
/// siehe `Package.swift`) der verlässliche Weg, den tatsächlich resolvten Farbwert zu prüfen.
@Suite("DesignTokens — Leinwand-Werte")
struct DesignTokensTests {
    @Test("Mehr-Tab besitzt eine stabile Identität und ein System-Icon")
    func moreTabPresentation() {
        #expect(AppTab.more.id == "more")
        #expect(AppTab.more.systemImage == "ellipsis")
    }

    @Test("Einstellungen routen je nach Plattform direkt oder über Mehr")
    func settingsEntryTab() {
        #expect(AppTab.settingsEntryTab(usesMoreHub: true) == .more)
        #expect(AppTab.settingsEntryTab(usesMoreHub: false) == .settings)
    }

    private static let tolerance: Double = 0.01

    private struct ResolvedColor {
        let red: Double
        let green: Double
        let blue: Double
        var alpha: Double = 1
    }

    private static func rgba(_ color: Color) -> ResolvedColor {
        let uiColor = UIColor(color)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return ResolvedColor(
            red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha)
        )
    }

    /// `chipFill` ist halbtransparent — Kontrast wird gegen die compositierte Fläche auf dem Boden gemessen.
    private static func composite(overlay: Color, over background: Color) -> ResolvedColor {
        let overlayColor = rgba(overlay)
        let base = rgba(background)
        let alpha = overlayColor.alpha
        let inverse = 1 - alpha
        return ResolvedColor(
            red: overlayColor.red * alpha + base.red * inverse,
            green: overlayColor.green * alpha + base.green * inverse,
            blue: overlayColor.blue * alpha + base.blue * inverse
        )
    }

    private static func contrastRatio(_ text: Color, compositeSurface: Color, over background: Color) -> Double {
        let surface = composite(overlay: compositeSurface, over: background)
        let textColor = rgba(text)
        let textLuminance = relativeLuminance(textColor)
        let surfaceLuminance = relativeLuminance(surface)
        let lighter = max(textLuminance, surfaceLuminance)
        let darker = min(textLuminance, surfaceLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func expectClose(
        _ color: Color,
        red: Double,
        green: Double,
        blue: Double,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let resolved = rgba(color)
        #expect(abs(resolved.red - red) <= tolerance, "red channel", sourceLocation: sourceLocation)
        #expect(abs(resolved.green - green) <= tolerance, "green channel", sourceLocation: sourceLocation)
        #expect(abs(resolved.blue - blue) <= tolerance, "blue channel", sourceLocation: sourceLocation)
    }

    // MARK: - Accent (scheme-abhängig, B-460)

    @Test("accent(for: .light) ist das nachgeschärfte Amber #a04e00")
    func accentLightIsAmber() {
        Self.expectClose(DesignTokens.accent(for: .light), red: 0xa0 / 255, green: 0x4e / 255, blue: 0x00 / 255)
    }

    @Test("accent(for: .dark) ist helles Amber #ffb54d")
    func accentDarkIsLightAmber() {
        Self.expectClose(DesignTokens.accent(for: .dark), red: 0xff / 255, green: 0xb5 / 255, blue: 0x4d / 255)
    }

    // MARK: - Background (echtes Schwarz, B-561)

    @Test("background(for: .light) ist das neutrale Warmweiß #f6f4f0 (keine CINÉ-Creme mehr)")
    func backgroundLightIsNeutralWarmWhite() {
        Self.expectClose(DesignTokens.background(for: .light), red: 0xf6 / 255, green: 0xf4 / 255, blue: 0xf0 / 255)
    }

    @Test("background(for: .dark) ist das warme Tiefgrau #15120f, kein reines Schwarz")
    func backgroundDarkIsWarmDeepGray() {
        Self.expectClose(DesignTokens.background(for: .dark), red: 0x15 / 255, green: 0x12 / 255, blue: 0x0f / 255)
    }

    // MARK: - CTA (neu, B-460)

    @Test("ctaForeground (Beschriftung der deaktivierten Aktion) ist Tiefbraun #3a2005")
    func ctaForegroundIsDeepBrown() {
        Self.expectClose(DesignTokens.ctaForeground, red: 0x3a / 255, green: 0x20 / 255, blue: 0x05 / 255)
    }

    // MARK: - Deaktivierter CTA (B-605, Gerätebefund Apple TV 2026-07-29)

    @Test("ctaDisabledFill ist das entsättigte Amber #d99a4d")
    func ctaDisabledFillIsMutedAmber() {
        Self.expectClose(DesignTokens.ctaDisabledFill, red: 0xd9 / 255, green: 0x9a / 255, blue: 0x4d / 255)
    }

    /// Die eigentliche Zusicherung hinter B-605 — nicht der Farbwert, sondern die REGEL: Ein
    /// deaktivierter CTA bleibt LESBAR. Das vorherige `.opacity(… ? 1 : 0.45)` auf dem gesamten
    /// Button fiel hier auf 1.95:1 (Hell) bzw. 2.27:1 (Dunkel) und war im Dunkelmodus vollständig
    /// unsichtbar. Die 4.5:1-Schwelle (statt der 3:1 für großen Text) ist bewusst gewählt: die
    /// geteilte `SettingsTMDBSection` setzt nur `.subheadline`, zählt also als normaler Text.
    @Test("ctaForeground auf ctaDisabledFill erfüllt WCAG-AA (≥4.5:1) — deaktivierter CTA bleibt lesbar")
    func disabledCTAForegroundMeetsWCAGTextContrast() {
        let ratio = Self.contrastRatio(DesignTokens.ctaForeground, DesignTokens.ctaDisabledFill)
        #expect(ratio >= 4.5)
    }

    /// **B-620: Eine abgeblendete Karte muss in BEIDEN Erscheinungsbildern lesbar bleiben.**
    ///
    /// Der Gerätebefund war eine Asymmetrie, nicht ein Totalausfall: Bei 0.45 lag Schrift-zu-Fläche
    /// im Hellmodus bei 2.90:1 und verfehlte damit knapp die 3:1-Schwelle für große Schrift, während
    /// der Dunkelmodus mit 3.88:1 durchkam — deshalb fiel es nur im Hellmodus auf. Genau diese
    /// Asymmetrie macht den Wert testwürdig: Wer ihn wieder senkt, sieht es im Dunkeln nicht.
    ///
    /// Gerechnet wird der echte Kompositionsweg von `.opacity` auf dem GESAMTEN Baum: Schrift und
    /// Kartenfläche werden beide mit demselben Alpha gegen den Boden gemischt, und erst danach
    /// verglichen. Die 3:1-Schwelle gilt, weil die Karten-Schriften hier 30 pt und mehr tragen
    /// (große Schrift nach WCAG); deaktivierte Bedienelemente sind von der Pflicht ohnehin
    /// ausgenommen — geprüft wird die Lesbarkeit, nicht eine Vorschrift.
    @Test("disabledCardOpacity hält Schrift auf Karte in Hell und Dunkel über 3:1")
    func disabledCardStaysReadableInBothSchemes() {
        for scheme in [ColorScheme.light, .dark] {
            let alpha = DesignTokens.disabledCardOpacity
            let boden = DesignTokens.background(for: scheme)
            let schrift = Self.composite(
                overlay: DesignTokens.primaryText(for: scheme).opacity(alpha), over: boden
            )
            let karte = Self.composite(
                overlay: DesignTokens.elevatedBackground(for: scheme).opacity(alpha), over: boden
            )
            #expect(Self.contrastRatio(schrift, karte) >= 3.0, "Erscheinungsbild \(scheme)")
        }
    }

    /// Die Gegenprobe zum Test darüber: **Die Karte muss weiter erkennbar „aus" aussehen.** Ein Wert,
    /// der nur den Kontrast maximiert, wäre 1.0 — und damit wäre der Zustand unsichtbar. Der
    /// Unterschied zum aktiven Zustand ist die andere Hälfte der Zusage.
    @Test("disabledCardOpacity bleibt deutlich unter dem aktiven Zustand")
    func disabledCardStillReadsAsDisabled() {
        #expect(DesignTokens.disabledCardOpacity < 0.7)
        #expect(DesignTokens.disabledCardOpacity > 0.4)
    }

    /// Deckkraft ist als Zustandssignal ersetzt, nicht ergänzt — die Fläche muss deshalb in BEIDEN
    /// Modi gegen den Boden erkennbar bleiben, sonst verschwindet der Knopf als Ganzes. Deaktivierte
    /// Komponenten sind von der 3:1-Schwelle für Bedienelemente (WCAG 1.4.11) ausgenommen; geprüft
    /// wird hier die schwächere, aber notwendige Sichtbarkeitsgrenze.
    @Test("ctaDisabledFill bleibt in Hell und Dunkel gegen den Boden erkennbar (≥2:1)")
    func disabledCTAFillStaysVisibleAgainstBothBackgrounds() {
        for scheme in [ColorScheme.light, .dark] {
            let ratio = Self.contrastRatio(DesignTokens.ctaDisabledFill, DesignTokens.background(for: scheme))
            #expect(ratio >= 2.0, "Boden \(scheme)")
        }
    }

    /// Der deaktivierte Zustand muss sich vom aktiven UNTERSCHEIDEN — sonst wäre der Fix rein
    /// kosmetisch und die Nutzerin könnte „gültig" nicht mehr von „unvollständig" trennen. Geprüft
    /// gegen die Aktionsfüllung (`actionFill`), die die aktive Fläche vertritt.
    @Test("ctaDisabledFill ist sichtbar matter als die aktive CTA-Fläche")
    func disabledCTAFillReadsAsMutedComparedToActiveFill() {
        let active = Self.rgba(DesignTokens.actionFill)
        let disabled = Self.rgba(DesignTokens.ctaDisabledFill)

        // Entsättigt: der Abstand zwischen stärkstem und schwächstem Kanal schrumpft.
        let activeSaturationSpan = max(active.red, active.green, active.blue) - min(active.red, active.green, active.blue)
        let disabledSaturationSpan = max(disabled.red, disabled.green, disabled.blue)
            - min(disabled.red, disabled.green, disabled.blue)
        #expect(disabledSaturationSpan < activeSaturationSpan)

        // ... und abgedunkelt: der Spitzenkanal liegt niedriger als beim aktiven Amber.
        #expect(max(disabled.red, disabled.green, disabled.blue) < max(active.red, active.green, active.blue))
    }

    // MARK: - Unverändert

    @Test("liveRed bleibt #ff453a")
    func liveRedIsUnchanged() {
        Self.expectClose(DesignTokens.liveRed, red: 1.0, green: 0.27, blue: 0.23)
    }

    // MARK: - Elevated (B-493, Gerätelauf 2026-07-15)

    @Test("elevatedBackground(for: .light) ist das warme Weiß #fffdf9 — nie reines Weiß")
    func elevatedLightIsWarmWhite() {
        Self.expectClose(
            DesignTokens.elevatedBackground(for: .light),
            red: 0xff / 255, green: 0xfd / 255, blue: 0xf9 / 255
        )
        #expect(Self.rgba(DesignTokens.elevatedBackground(for: .light)).blue < 1)
    }

    @Test("elevatedBackground(for: .dark) ist das warme #2a2520 und liegt über dem Boden")
    func elevatedDarkIsWarmSurface() {
        let floor = Self.rgba(DesignTokens.background(for: .dark))
        let card = Self.rgba(DesignTokens.elevatedBackground(for: .dark))
        #expect(card.red >= floor.red)
        #expect(card.green >= floor.green)
        #expect(card.blue >= floor.blue)
        Self.expectClose(
            DesignTokens.elevatedBackground(for: .dark),
            red: 0x2a / 255, green: 0x25 / 255, blue: 0x20 / 255
        )
    }

    @Test("chipFill ist opak und dieselbe Rolle wie die Fläche — abdunkeln läuft über Rollen")
    func chipFillIsTheSurfaceRole() {
        for scheme in [ColorScheme.light, .dark] {
            let chip = Self.rgba(DesignTokens.chipFill(for: scheme))
            let surface = Self.rgba(DesignTokens.elevatedBackground(for: scheme))
            #expect(chip.alpha == 1)
            #expect(abs(chip.red - surface.red) <= Self.tolerance)
            #expect(abs(chip.green - surface.green) <= Self.tolerance)
            #expect(abs(chip.blue - surface.blue) <= Self.tolerance)
        }
    }

    // MARK: - Kontrast (WCAG)

    /// Reine WCAG-Luminanz-Berechnung (`sRGB` → relative Luminanz, W3C-Formel) — bewusst NICHT
    /// über ein System-API, damit die Rechnung hier unabhängig nachvollziehbar bleibt.
    private static func relativeLuminance(_ resolved: ResolvedColor) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(resolved.red) + 0.7152 * linearize(resolved.green) + 0.0722 * linearize(resolved.blue)
    }

    /// `(L_hell + 0.05) / (L_dunkel + 0.05)` — Standard-WCAG-Kontrastformel.
    private static func contrastRatio(_ first: Color, _ second: Color) -> Double {
        contrastRatio(rgba(first), rgba(second))
    }

    /// Dieselbe Formel auf bereits compositierten Werten — nötig, sobald **beide** Seiten aus einer
    /// Mischung entstehen (B-620: Schrift UND Kartenfläche blenden gemeinsam gegen den Boden ab).
    private static func contrastRatio(_ first: ResolvedColor, _ second: ResolvedColor) -> Double {
        let firstLuminance = relativeLuminance(first)
        let secondLuminance = relativeLuminance(second)
        let lighter = max(firstLuminance, secondLuminance)
        let darker = min(firstLuminance, secondLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    @Test("accent(for: .light) erfüllt WCAG-AA-Textkontrast (≥4.5:1) auf background(for: .light)")
    func accentLightMeetsWCAGTextContrastOnLightBackground() {
        let ratio = Self.contrastRatio(DesignTokens.accent(for: .light), DesignTokens.background(for: .light))
        #expect(ratio >= 4.5)
    }

    @Test("primaryText auf chipFill (Hell) erfüllt WCAG-AA (≥4.5:1) — inaktive Filter-Pille (B-490)")
    func unselectedChipMeetsWCAGTextContrastOnLightBackground() {
        let ratio = Self.contrastRatio(
            DesignTokens.primaryText(for: .light),
            compositeSurface: DesignTokens.chipFill(for: .light),
            over: DesignTokens.background(for: .light)
        )
        #expect(ratio >= 4.5)
    }

    @Test("primaryText auf chipFill (Hell) erfüllt WCAG-AAA (≥7:1) — erhöhter Kontrast")
    func unselectedChipMeetsIncreasedContrastOnLightBackground() {
        let ratio = Self.contrastRatio(
            DesignTokens.primaryText(for: .light),
            compositeSurface: DesignTokens.chipFill(for: .light),
            over: DesignTokens.background(for: .light)
        )
        #expect(ratio >= 7.0)
    }

    @Test("primaryText auf chipFill (Dunkel) erfüllt WCAG-AA auf dem warmen Tiefgrau")
    func unselectedChipMeetsWCAGTextContrastOnDarkBackground() {
        let ratio = Self.contrastRatio(
            DesignTokens.primaryText(for: .dark),
            compositeSurface: DesignTokens.chipFill(for: .dark),
            over: DesignTokens.background(for: .dark)
        )
        #expect(ratio >= 4.5)
    }
}
