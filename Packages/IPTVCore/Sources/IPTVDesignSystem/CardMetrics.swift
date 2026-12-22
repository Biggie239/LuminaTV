import CoreGraphics
import SwiftUI

/// Maße im Inneren einer Karte und plattformabhängige Auflösung der Bausteine (B-898 R2,
/// Plan 4.3 bis 4.6). Reine Werte ohne Rendering — die Karten lesen hier, statt eigene Zahlen
/// zu tragen. Die Rollenabstände zwischen Karten stehen in `GridMetrics`.
public enum CardMetrics {
    /// Ob für das Apple TV gebaut wird (feste Maße, Fokusring statt Druckfeedback).
    public static var isTV: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    /// Radius von Plakaten und Querkarten (12; Apple TV 16). Der Fokusring folgt ihm.
    public static var radius: CGFloat { Radius.current.card }

    /// Radius kleiner Abzeichen (4; Apple TV 8).
    public static var badgeRadius: CGFloat { Radius.current.small }

    /// Karte zu Kartentext (Plan 4.4: 8; Apple TV 16).
    public static var cardToText: CGFloat { isTV ? Spacing.s16 : Spacing.s8 }

    /// Textzeilen im Kartentext (Plan 4.4: 8; Apple TV 16).
    public static var textLines: CGFloat { isTV ? Spacing.s16 : Spacing.s8 }

    /// Höhe des Fortschrittsbalkens im Bild (4; Apple TV 8).
    public static var progressHeight: CGFloat { isTV ? Spacing.progressBarTV : Spacing.progressBar }

    /// Abstand eines Abzeichens zum Kartenrand (8; Apple TV 12).
    public static var badgeInset: CGFloat { isTV ? Spacing.s12 : Spacing.s8 }

    /// Innenabstand eines Abzeichens, waagerecht und senkrecht.
    public static var badgePadding: (horizontal: CGFloat, vertical: CGFloat) {
        isTV ? (Spacing.s12, Spacing.s8) : (Spacing.s8, Spacing.s4)
    }

    /// Nennhöhe einer Textzeile im Kartentitel (Beschreibung: 15 pt, Apple TV 29 pt), gerundet auf
    /// ein Vielfaches von 4. Auf iPhone und iPad wächst sie mit Dynamic Type (`PosterCardText`).
    public static var titleLineHeight: CGFloat { isTV ? 36 : 20 }

    /// Nennhöhe der Meta-Zeile (Meta: 13 pt, Apple TV 25 pt), gerundet auf ein Vielfaches von 4.
    public static var metaLineHeight: CGFloat { isTV ? 32 : 16 }

    /// Reservierte Höhe des Kartentexts bei Standardschrift: Titel einzeilig, Meta einzeilig
    /// (Plan 4.3). Alle Karten einer Reihe stehen so auf einer Linie, auch wenn Angaben fehlen.
    public static var reservedTextHeight: CGFloat {
        titleLineHeight + textLines + metaLineHeight
    }

    /// Reservierte Höhe mit **zweizeiligem** Titel (Apple TV, B-898 R4): zwei Titelzeilen, Meta
    /// einzeilig — auf dem Apple TV 2 × 36 + 16 + 32 = 120 statt 84. Der Block steht immer, auch bei
    /// kurzem Titel; die Zeilenzahl hängt nie am Inhalt.
    public static var reservedTwoLineTextHeight: CGFloat {
        twoLineTitleHeight + textLines + metaLineHeight
    }

    /// Höhe des Titelfeldes mit zwei Zeilen.
    public static var twoLineTitleHeight: CGFloat { 2 * titleLineHeight }

    /// Reservierte Höhe, wenn nur eine Zeile (Restzeit unter einem Plakat) gezeigt wird.
    public static var reservedCaptionHeight: CGFloat { metaLineHeight }

    /// Bedienelement-Maße für ein Breitenklasse-Paar: Apple TV, iPad (breit) oder iPhone (kompakt).
    public static func controls(isRegularWidth: Bool) -> ControlMetrics {
        if isTV { return .tv }
        return isRegularWidth ? .pad : .phone
    }
}

/// Eine Zeile Text auf einer Karte (Titel oder Meta) in der Schrift der Rolle — Titel halbfett.
/// Gedeckelt bei `accessibility1` wie bisher: Die Zeile ist so breit wie das Plakat.
struct PosterCardText: View {
    enum Style {
        /// Kartentitel: Rolle „Beschreibung“, halbfett, Text primär.
        case title
        /// Meta oder Restzeit: Rolle „Meta“, Text sekundär.
        case meta
    }

    let text: String?
    let style: Style
    let width: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .subheadline) private var scaledTitleLine = CardMetrics.titleLineHeight
    @ScaledMetric(relativeTo: .footnote) private var scaledMetaLine = CardMetrics.metaLineHeight

    var body: some View {
        // Die Zeile bleibt auch ohne Text stehen: reservierte Höhe (Plan 4.3), nie aus dem Inhalt.
        Text(verbatim: text ?? " ")
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(width: width, height: lineHeight, alignment: .leading)
            .accessibilityHidden(text == nil)
    }

    private var font: Font {
        switch style {
        case .title: TextRole.description.font.weight(.semibold)
        case .meta: TextRole.meta.font
        }
    }

    private var color: Color {
        switch style {
        case .title: DesignTokens.primaryText(for: colorScheme)
        case .meta: DesignTokens.secondaryText(for: colorScheme)
        }
    }

    private var lineHeight: CGFloat {
        switch style {
        case .title: scaledTitleLine
        case .meta: scaledMetaLine
        }
    }
}
