import CoreGraphics

/// Wo das Logo im Logofeld steht (Nutzerentscheid N9, offen: Standard mittig).
public enum ChannelLogoAlignment: Equatable, Sendable {
    /// Mittig im Feld: Textspalte fluchtet, die Logos stehen als ruhige Spalte.
    case center
    /// Linksbündig an der Randlinie.
    case leading
}

/// Rollen der Logofelder (B-898 R8, Plan 5.2). Jede Fläche mit Senderlogo nimmt ihr Feld aus
/// `LogoFieldMetrics`; Ansichten bauen keine Felder mehr aus Zahlen.
public enum LogoFieldRole: CaseIterable, Sendable {
    /// Senderzeile, Favoriten-Live, Quellenliste, Player-Senderwahl; Suche Live nur auf iPhone und iPad.
    case row
    /// Zeile bei Bedienungshilfe-Schrift (iPhone, iPad): die eine benannte Ausnahme vom Verhältnis 3:2.
    case rowAccessibility
    /// Raster-Senderspalte, iPhone-Player-Kopf, auf dem Apple TV auch Suche Live und Info-Blatt.
    case compact
    /// Sendungs-Info und Info-Blatt des Rasters (iPhone, iPad).
    case small
    /// Zap-Banner (Apple TV).
    case banner
    /// Player-Kopf bei Live (Apple TV).
    case playerHeader
}

/// Maßklasse eines Logofelds: `small` unter 520 pt Fensterbreite, `regular` ab M, `tv` auf dem Apple TV.
public enum LogoFieldClass: Equatable, Sendable {
    case small, regular, tv

    /// Nach der Fensterbreite (Grenze wie `GridMetrics.mediumThreshold`).
    public init(windowWidth: CGFloat, isTV: Bool = false) {
        if isTV {
            self = .tv
        } else {
            self = windowWidth < GridMetrics.mediumThreshold ? .small : .regular
        }
    }

    /// Nach der **verfügbaren Rasterbreite** des Programm-Rasters (Fassung 2, F4): Das Raster
    /// entscheidet nach seiner eigenen Breite und der Schwelle 700, nicht nach der Fensterbreite.
    public init(gridWidth: CGFloat, isTV: Bool = false) {
        if isTV {
            self = .tv
        } else {
            self = gridWidth < LogoFieldMetrics.gridRegularThreshold ? .small : .regular
        }
    }
}

public extension LogoFieldClass {
    /// Klasse für die Plattform, für die gebaut wird: auf dem Apple TV immer `.tv`, sonst nach der
    /// gemessenen Breite (`init(windowWidth:)`). Die eine Stelle für Standardwert und Modifier der
    /// gemeinsamen Zeilen.
    static func forPlatform(windowWidth: CGFloat) -> LogoFieldClass {
        #if os(tvOS)
        LogoFieldClass(windowWidth: windowWidth, isTV: true)
        #else
        LogoFieldClass(windowWidth: windowWidth)
        #endif
    }
}

/// Reine Rechnung der Logofelder (B-898 R8a-1, Plan 5.2; verbindlich auch für B-904).
///
/// Alle Felder sind 3:2 und Vielfache von 4, mit genau einer benannten Ausnahme: `rowAccessibility`
/// (48 × 48). Das Feld ist die Fläche **ohne Innenrand** (`ChannelLogoSlot.contentSize`); die
/// Einrückung im Plättchen zählt nicht mit, sonst hinge das B-904-Urteil am Ton des Logos.
public enum LogoFieldMetrics {
    /// Schwelle des Programm-Rasters (B-878), ab der die Rasterspalte die größere Rolle wählt.
    public static let gridRegularThreshold: CGFloat = 700 // raster-ausnahme: Schwelle 700 aus B-878, keine Breitenklasse

    /// Feldgröße einer Rolle. Wo eine Rolle auf einer Klasse nicht vorkommt („entfällt“ im Plan),
    /// gilt die nächstliegende definierte: Bedienungshilfe-Zeile → Zeile, Klein → Kompakt (Apple TV),
    /// Banner und Player-Kopf außerhalb des Apple TV → Zeile bzw. Kompakt.
    public static func field(role: LogoFieldRole, class fieldClass: LogoFieldClass) -> CGSize {
        switch (role, fieldClass) {
        case (.rowAccessibility, .small), (.rowAccessibility, .regular):
            CGSize(width: 48, height: 48)
        case (.row, _), (.rowAccessibility, _), (.banner, _):
            row(fieldClass)
        case (.compact, .small):
            CGSize(width: 60, height: 40)
        case (.compact, .regular):
            CGSize(width: 72, height: 48)
        case (.compact, .tv), (.small, .tv):
            CGSize(width: 96, height: 64)
        case (.small, _):
            CGSize(width: 48, height: 32)
        case (.playerHeader, .tv):
            CGSize(width: 120, height: 80)
        case (.playerHeader, _):
            field(role: .compact, class: fieldClass)
        }
    }

    /// Ob die Rolle auf dieser Klasse im Plan vorkommt (sonst greift der Ersatz aus `field`).
    public static func isDefined(role: LogoFieldRole, class fieldClass: LogoFieldClass) -> Bool {
        switch role {
        case .row, .compact: true
        case .rowAccessibility, .small: fieldClass != .tv
        case .banner, .playerHeader: fieldClass == .tv
        }
    }

    /// Das Feld als `ChannelLogoSlot`: Plättchen-Einrückung 4 (Apple TV 8), Plättchen-Radius mittel
    /// (8, Apple TV 16), Beschnitt deckender Logos Radius klein (4, Apple TV 8).
    public static func slot(
        role: LogoFieldRole,
        class fieldClass: LogoFieldClass,
        alignment: ChannelLogoAlignment = .center
    ) -> ChannelLogoSlot {
        let size = field(role: role, class: fieldClass)
        let radius = fieldClass == .tv ? Radius.tv : Radius.touch
        return ChannelLogoSlot(
            width: size.width, height: size.height,
            plateInset: fieldClass == .tv ? 8 : 4,
            plateRadius: radius.medium, clipRadius: radius.small,
            alignment: alignment
        )
    }

    private static func row(_ fieldClass: LogoFieldClass) -> CGSize {
        switch fieldClass {
        case .small: ControlMetrics.phone.logoField
        case .regular: ControlMetrics.pad.logoField
        case .tv: ControlMetrics.tv.logoField
        }
    }
}
