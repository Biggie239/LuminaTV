import SwiftUI

/// Schriftrollen der Zustandsflächen (Reset-Fortschritt, Speicher nicht verfügbar, Startfehler, Quellenwechsel).
/// iPhone und iPad behalten ihre Textstile unverändert (Dynamic Type); Apple TV nimmt die festen Leinwand-Rollen
/// (`TextRole`, nichts unter 25 pt; B-898 R10b-3).
extension Font {
    /// Titel einer Zustandsfläche.
    public static var statePanelTitle: Font {
        #if os(tvOS)
        TextRole.rowTitle.font
        #else
        .title2.weight(.bold)
        #endif
    }

    /// Fließtext und Erklärungen.
    public static var statePanelBody: Font {
        #if os(tvOS)
        TextRole.body.font
        #else
        .body
        #endif
    }

    /// Kleingedrucktes und Hinweise.
    public static var statePanelNote: Font {
        #if os(tvOS)
        TextRole.meta.font
        #else
        .footnote
        #endif
    }

    /// Hervorgehobenes Kleingedrucktes (Zähler der Fehlversuche).
    public static var statePanelNoteStrong: Font {
        #if os(tvOS)
        TextRole.meta.font.weight(.semibold)
        #else
        .footnote.weight(.semibold)
        #endif
    }

    /// Fehlerkennung in fester Zeichenbreite.
    public static var statePanelCode: Font {
        #if os(tvOS)
        TextRole.meta.font.monospaced()
        #else
        .footnote.monospaced()
        #endif
    }

    /// Symbol über dem Titel (Warnung, Haken, Pfeile).
    public static var statePanelSymbol: Font {
        #if os(tvOS)
        .system(size: TextRole.display.spec.tvPoints)
        #else
        // raster-ausnahme: Symbolgröße auf iPhone und iPad unverändert (R10a-6); Apple TV folgt der Rolle `display`.
        .system(size: 44)
        #endif
    }

    /// Wortmarke „LuminaTV“ im Quellenwechsel.
    public static var statePanelWordmark: Font {
        #if os(tvOS)
        TextRole.rowTitle.font
        #else
        .title.bold()
        #endif
    }

    /// Große Überschrift im Quellenwechsel.
    public static var statePanelHeadline: Font {
        #if os(tvOS)
        TextRole.pageTitle.font
        #else
        .largeTitle.bold()
        #endif
    }

    /// Untertitel (Name der Zielquelle).
    public static var statePanelSubtitle: Font {
        #if os(tvOS)
        TextRole.description.font
        #else
        .title3
        #endif
    }

    /// Beschriftung der Etappen-Kapseln im Quellenwechsel.
    public static var statePanelStage: Font {
        #if os(tvOS)
        TextRole.lineTitle.font
        #else
        .callout.weight(.semibold)
        #endif
    }

    /// Ziffer einer PIN-Taste (Jugendschutz Apple TV, R10b-4): feste Ziffernbreite, auf jeder Plattform gleich.
    public static var statePanelPINDigit: Font {
        // raster-ausnahme: Ziffernschrift der PIN-Tasten, keine Rolle in `TextRole` (R10b-4)
        .system(size: 56, weight: .semibold).monospacedDigit()
    }
}
