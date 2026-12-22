import CoreGraphics
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R2: Maße im Inneren einer Karte und Bedienelemente (Plan 4.4 bis 4.6).
@Suite("Leinwand — Kartenmaße (CardMetrics)")
struct CardMetricsTests {
    @Test("Alle Maße der Karte sind Vielfache von 4 und liegen auf der Skala")
    func metricsAreMultiplesOfFour() {
        let values: [CGFloat] = [
            CardMetrics.cardToText, CardMetrics.textLines, CardMetrics.badgeInset,
            CardMetrics.titleLineHeight, CardMetrics.metaLineHeight, CardMetrics.reservedTextHeight,
            CardMetrics.badgePadding.horizontal, CardMetrics.badgePadding.vertical
        ]
        for value in values {
            #expect(value.truncatingRemainder(dividingBy: 4) == 0, "\(value)")
        }
        for value in [CardMetrics.cardToText, CardMetrics.textLines, CardMetrics.badgeInset] {
            #expect(Spacing.isOnScale(value), "\(value)")
        }
    }

    @Test("Karte zu Kartentext und Textzeilen: 8 auf iPhone und iPad (Plan 4.4)")
    func gapsMatchThePlan() {
        #if !os(tvOS)
        #expect(CardMetrics.cardToText == 8)
        #expect(CardMetrics.textLines == 8)
        #endif
        #expect(CardMetrics.cardToText == GridMetrics(windowWidth: 393, isTV: CardMetrics.isTV).cardToCardText)
        #expect(CardMetrics.textLines == GridMetrics(windowWidth: 393, isTV: CardMetrics.isTV).textLines)
    }

    @Test("Der Kartenradius ist der Radius „Karte“ der Plattform")
    func radiusIsTheCardRadius() {
        #expect(CardMetrics.radius == Radius.current.card)
        #expect(CardMetrics.badgeRadius == Radius.current.small)
        #expect(Radius.current.all.contains(CardMetrics.radius))
        #expect(Radius.touch.card == 12 && Radius.tv.card == 16)
    }

    @Test("Der Fortschrittsbalken ist 4 pt hoch (Apple TV 8 pt)")
    func progressBarHeight() {
        #expect(CardMetrics.progressHeight == (CardMetrics.isTV ? 8 : 4))
        #expect(CardMetrics.progressHeight == (CardMetrics.isTV ? Spacing.progressBarTV : Spacing.progressBar))
    }

    @Test("Der reservierte Kartentext trägt Titel und Meta einzeilig")
    func reservedTextHeight() {
        #expect(CardMetrics.reservedTextHeight
            == CardMetrics.titleLineHeight + CardMetrics.textLines + CardMetrics.metaLineHeight)
        #expect(CardMetrics.reservedCaptionHeight == CardMetrics.metaLineHeight)
        #expect(CardMetrics.reservedTextHeight > CardMetrics.reservedCaptionHeight)
    }

    @Test("Zweizeiliger Kartentitel: zwei Titelzeilen, Abstand und Meta — Apple TV 120 pt")
    func reservedTwoLineTextHeight() {
        #expect(CardMetrics.reservedTwoLineTextHeight
            == 2 * CardMetrics.titleLineHeight + CardMetrics.textLines + CardMetrics.metaLineHeight)
        #expect(CardMetrics.reservedTwoLineTextHeight
            == CardMetrics.reservedTextHeight + CardMetrics.titleLineHeight)
        #expect(CardMetrics.twoLineTitleHeight == 2 * CardMetrics.titleLineHeight)
        #expect(CardMetrics.reservedTwoLineTextHeight.truncatingRemainder(dividingBy: 4) == 0)
        #if os(tvOS)
        #expect(CardMetrics.reservedTwoLineTextHeight == 120)
        #endif
    }

    @Test("Bedienelemente: iPhone 48, iPad 56, Apple TV 64 hoch; runder Glasknopf 44 und 64")
    func controlsByWidth() {
        #if os(tvOS)
        #expect(CardMetrics.controls(isRegularWidth: false) == .tv)
        #expect(CardMetrics.controls(isRegularWidth: true) == .tv)
        #else
        #expect(CardMetrics.controls(isRegularWidth: false).buttonHeight == 48)
        #expect(CardMetrics.controls(isRegularWidth: true).buttonHeight == 56)
        #expect(CardMetrics.controls(isRegularWidth: false).glassCircle == 44)
        #endif
        #expect(ControlMetrics.tv.buttonHeight == 64 && ControlMetrics.tv.glassCircle == 64)
    }

    @Test("Chips: 32 hoch mit 12 Innenabstand und 8 Abstand, Apple TV 56 / 24 / 16")
    func chipMetrics() {
        let touch = GridMetrics(windowWidth: 393).chip
        #expect(touch.height == 32 && touch.inset == 12 && touch.gap == 8)
        let tv = GridMetrics(windowWidth: 1920, isTV: true).chip
        #expect(tv.height == 56 && tv.inset == 24 && tv.gap == 16)
    }
}

/// B-898 R2: Initialen im Besetzungskreis (Rückfall ohne Bild).
@Suite("Leinwand — Besetzungskreis (CastInitials)")
struct CastInitialsTests {
    @Test("Zwei Wörter: erster Buchstabe des ersten und des letzten Wortes")
    func twoWords() {
        #expect(CastInitials.initials(from: "Lina Voss") == "LV")
        #expect(CastInitials.initials(from: "Philip Seymour Hoffman") == "PH")
    }

    @Test("Ein Wort: nur der erste Buchstabe, großgeschrieben")
    func oneWord() {
        #expect(CastInitials.initials(from: "cher") == "C")
    }

    @Test("Bindestrich trennt Wörter")
    func hyphen() {
        #expect(CastInitials.initials(from: "Anna-Lena Brandt") == "AB")
    }

    @Test("Leer, nur Leerraum: nichts")
    func empty() {
        #expect(CastInitials.initials(from: "") == "")
        #expect(CastInitials.initials(from: "   ") == "")
    }

    @Test("Umlaute und Akzente bleiben erhalten")
    func diacritics() {
        #expect(CastInitials.initials(from: "Ólafur Arnalds") == "ÓA")
        #expect(CastInitials.initials(from: "émile zola") == "ÉZ")
    }
}

/// B-898 R2: Die deckenden Abzeichen halten Kontrast auf jedem Bild (Text auf deckender Fläche).
@Suite("Leinwand — Abzeichen-Kontrast (PosterBadge)")
struct PosterBadgeContrastTests {
    private func contrast(_ foreground: Color, _ ground: Color) -> Double {
        ContrastRGB.contrast(ContrastRGB(foreground), ContrastRGB(ground))
    }

    @Test("Heller Text auf dunkler Abzeichenfläche (LIVE, Wertung, Rang, Favorit): mindestens 7:1")
    func darkBadge() {
        let ratio = contrast(DesignTokens.primaryText(for: .dark), DesignTokens.background(for: .dark))
        #expect(ratio >= 7, "\(ratio)")
    }

    @Test("Wertungsstern (Text sekundär) auf der Abzeichenfläche: mindestens 4,5:1")
    func ratingStar() {
        let ratio = contrast(DesignTokens.secondaryText(for: .dark), DesignTokens.background(for: .dark))
        #expect(ratio >= 4.5, "\(ratio)")
    }

    @Test("NEU invertiert: dunkler Text auf hellem Grund, mindestens 7:1")
    func invertedBadge() {
        let ratio = contrast(DesignTokens.background(for: .dark), DesignTokens.primaryText(for: .dark))
        #expect(ratio >= 7, "\(ratio)")
    }

    @Test("Statuspunkt LIVE gegen die Abzeichenfläche: mindestens 3:1 (Zeichen, kein Text)")
    func liveDot() {
        let ratio = contrast(DesignTokens.liveRed, DesignTokens.background(for: .dark))
        #expect(ratio >= 3, "\(ratio)")
    }

    @Test("Fortschritt: Amber auf der Spur (Fläche 2 dunkel) mindestens 3:1")
    func progressOnTrack() {
        let ratio = contrast(DesignTokens.actionFill, DesignTokens.surface2(for: .dark))
        #expect(ratio >= 3, "\(ratio)")
    }

    @Test("Primärknopf: Beschriftung auf Aktion mindestens 7:1")
    func primaryButton() {
        let ratio = contrast(DesignTokens.onAction, DesignTokens.actionFill)
        #expect(ratio >= 7, "\(ratio)")
    }
}
