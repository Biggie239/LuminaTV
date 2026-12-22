import CoreGraphics

/// Das Raster der Leinwand-Sprache als reine Rechnung (B-898, Plan 4.2 bis 4.4). Kein Rendering,
/// keine Umgebung: Fensterbreite und Plattform hinein, Maße heraus.
///
/// **Entscheidend ist die Breite des Fensters, nicht das Gerät** (iPhone Duo, veränderliche
/// iPad-Fenster). Die Grenzen 520 und 780 sind die heutigen aus B-815.
///
/// **Rundung:** Alle Kartenbreiten sind **ungerundet**, damit Karten, Abstände und Ränder die
/// Fensterbreite exakt füllen und Reihen genau n + ½ Karten zeigen. Gerundet wird erst beim Zeichnen
/// auf das Pixelraster des Geräts (`pixelRounded(_:scale:)`); die Höhe folgt aus dem Verhältnis.
/// Ganze Punkte gleichzeitig mit festen Abständen und exakten Rändern gehen rechnerisch nicht immer
/// auf (393 pt: 3 × 109 + 2 × 12 + 2 × 20 = 391).
public struct GridMetrics: Equatable, Sendable {
    // MARK: - Breitenklassen

    /// Breitenklasse nach Fensterbreite; `tv` gilt für das Apple TV unabhängig von der Breite.
    public enum WidthClass: String, CaseIterable, Sendable {
        case s, m, l, xl, tv
    }

    /// Untere Grenze von Klasse M (B-815).
    public static let mediumThreshold: CGFloat = 520
    /// Untere Grenze von Klasse L (B-815).
    public static let largeThreshold: CGFloat = 780
    /// Untere Grenze von Klasse XL.
    public static let extraLargeThreshold: CGFloat = 1100

    /// Gedeckelte Inhaltsbreite der Einstellungs-Formulare auf dem Apple TV (B-417): ≈ tvOS-typische Panel-Breite
    /// auf der 1920er-Bühne. Bewusst neben der Skala; der Wert ist gemessen und bleibt.
    public static let tvSettingsFormMaxWidth: CGFloat = 1100

    /// Breite, nach der Rand und Titel einer Listenseite rechnen (B-898 R7a/R7b): die gemessene Fensterbreite.
    /// Vor der ersten Messung (`0`) trägt die Größenklasse nur als Anfangswert — regulär ab Klasse M, sonst S —,
    /// danach gilt allein die Breite.
    public static func resolvedWindowWidth(measured: CGFloat, isRegularSizeClass: Bool) -> CGFloat {
        if measured > 0 { return measured }
        return isRegularSizeClass ? mediumThreshold : 0
    }

    public static func widthClass(forWidth width: CGFloat, isTV: Bool = false) -> WidthClass {
        if isTV { return .tv }
        if width < mediumThreshold { return .s }
        if width < largeThreshold { return .m }
        if width < extraLargeThreshold { return .l }
        return .xl
    }

    // MARK: - Kartenarten

    /// Genau vier Kartenarten mit festem Seitenverhältnis.
    public enum CardKind: CaseIterable, Sendable {
        /// 2:3 — Filme, Serien, Suche, Favoriten.
        case poster
        /// 16:9 — Weiterschauen, Folgen, Szenenbilder.
        case landscape
        /// 3:2 — Senderlogos, frei stehend.
        case logo
        /// 1:1 — Besetzung.
        case circle

        /// Breite geteilt durch Höhe.
        public var aspectRatio: CGFloat {
            switch self {
            case .poster: 2.0 / 3.0
            case .landscape: 16.0 / 9.0
            case .logo: 3.0 / 2.0
            case .circle: 1
            }
        }
    }

    // MARK: - Eingabe und Spalten

    public let windowWidth: CGFloat
    public let widthClass: WidthClass

    public init(windowWidth: CGFloat, isTV: Bool = false) {
        self.windowWidth = windowWidth
        self.widthClass = Self.widthClass(forWidth: windowWidth, isTV: isTV)
    }

    /// Rand links = rechts (Plan 4.2). Apple TV: 80, oben und unten `verticalMargin`.
    public var margin: CGFloat {
        switch widthClass {
        case .s: Spacing.s20
        case .m, .l, .xl: Spacing.s32
        case .tv: Spacing.s80
        }
    }

    /// Rand oben und unten — nur auf dem Apple TV (sichere Ränder) abweichend vom seitlichen.
    public var verticalMargin: CGFloat {
        widthClass == .tv ? 60 : margin
    }

    /// Spaltenabstand = Abstand zwischen Karten.
    public var columnGap: CGFloat {
        switch widthClass {
        case .s: Spacing.s12
        case .m, .l, .xl: Spacing.s16
        case .tv: Spacing.s40
        }
    }

    /// Anzahl Hilfsspalten, die Textblöcke und Knopfreihen ordnen.
    public var helperColumns: Int {
        widthClass == .s ? 6 : 12
    }

    /// Breite des Inhaltsbereichs zwischen den Rändern.
    public var contentWidth: CGFloat {
        windowWidth - 2 * margin
    }

    /// Breite von `span` Hilfsspalten samt der Abstände dazwischen.
    public func columnSpanWidth(_ span: Int) -> CGFloat {
        let columns = CGFloat(helperColumns)
        let columnWidth = (contentWidth - (columns - 1) * columnGap) / columns
        return CGFloat(span) * columnWidth + CGFloat(max(span - 1, 0)) * columnGap
    }

    /// Höchste Breite für Fließtext: 640 pt (Apple TV 860 pt).
    public var readableTextWidth: CGFloat {
        widthClass == .tv ? 860 : 640
    }

    // MARK: - Karten je Breite (Plan 4.3)

    /// Anzahl ganzer Karten im Plakat-Raster: 3 · 4 · 6 · 6 · 7.
    public var posterGridColumns: Int {
        switch widthClass {
        case .s: 3
        case .m: 4
        case .l, .xl: 6
        case .tv: 7
        }
    }

    /// Anzahl **ganzer** Karten in der Plakat-Reihe (zusätzlich eine halbe): 2 · 3 · 4 · 6 · 7.
    public var posterRailWholeCards: Int {
        switch widthClass {
        case .s: 2
        case .m: 3
        case .l: 4
        case .xl: 6
        case .tv: 7
        }
    }

    /// Anzahl **ganzer** Karten in der Querkarten-Reihe (zusätzlich eine halbe): 1 · 2 · 2 · 3 · 3.
    public var landscapeRailWholeCards: Int {
        switch widthClass {
        case .s: 1
        case .m, .l: 2
        case .xl, .tv: 3
        }
    }

    /// Kartenbreite im Raster: (Fensterbreite − 2 × Rand − Spur − (n − 1) × Abstand) ÷ n, ungerundet.
    /// `trailingReserve` ist eine zusätzliche Spur rechts neben den Karten (Apple TV: Sprungleiste, B-898 R7e); ohne
    /// sie gilt die Formel wie bisher.
    public func gridCardWidth(columns: Int, trailingReserve: CGFloat = 0) -> CGFloat {
        let count = CGFloat(columns)
        return (windowWidth - 2 * margin - trailingReserve - (count - 1) * columnGap) / count
    }

    /// Kartenbreite in einer Reihe mit `wholeCards` ganzen Karten und einer halben:
    /// (Fensterbreite − Rand − n × Abstand) ÷ (n + ½), ungerundet. Die halbe Karte ist der
    /// Scroll-Hinweis; Reihen rasten an der linken Randlinie ein.
    public func railCardWidth(wholeCards: Int) -> CGFloat {
        let count = CGFloat(wholeCards)
        return (windowWidth - margin - count * columnGap) / (count + 0.5)
    }

    /// Höhe aus der Breite und dem Seitenverhältnis der Kartenart.
    public static func height(forWidth width: CGFloat, kind: CardKind) -> CGFloat {
        width / kind.aspectRatio
    }

    /// Plakat im Raster, ungerundet.
    public var posterGridCardSize: CGSize {
        size(width: gridCardWidth(columns: posterGridColumns), kind: .poster)
    }

    /// Plakat in der Reihe, ungerundet.
    public var posterRailCardSize: CGSize {
        size(width: railCardWidth(wholeCards: posterRailWholeCards), kind: .poster)
    }

    /// Querkarte in der Reihe, ungerundet.
    public var landscapeRailCardSize: CGSize {
        size(width: railCardWidth(wholeCards: landscapeRailWholeCards), kind: .landscape)
    }

    private func size(width: CGFloat, kind: CardKind) -> CGSize {
        CGSize(width: width, height: Self.height(forWidth: width, kind: kind))
    }

    /// Rundet erst beim Zeichnen auf das Pixelraster des Geräts (1 ÷ Bildschirmskala).
    public static func pixelRounded(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return value }
        return (value * scale).rounded() / scale
    }

    // MARK: - Rollenabstände (Plan 4.4) — ein Wert je Rolle, überall gleich

    /// Reihentitel zu Karten.
    public var rowTitleToCards: CGFloat { widthClass == .tv ? Spacing.s24 : Spacing.s12 }
    /// Karte zu Kartentext.
    public var cardToCardText: CGFloat { widthClass == .tv ? Spacing.s16 : Spacing.s8 }
    /// Reihe zu nächstem Reihentitel.
    public var rowToNextRowTitle: CGFloat {
        switch widthClass {
        case .s: Spacing.s32
        case .m, .l, .xl: Spacing.s40
        case .tv: Spacing.s64
        }
    }
    /// Bühne oder Kopf zu erstem Abschnitt.
    public var stageToFirstSection: CGFloat { rowToNextRowTitle }
    /// Textzeilen im Block.
    public var textLines: CGFloat { widthClass == .tv ? Spacing.s16 : Spacing.s8 }
    /// Blöcke im Kopf (Meta, Wertungen, Knöpfe).
    public var headerBlocks: CGFloat { widthClass == .tv ? Spacing.s24 : Spacing.s12 }
    /// Knöpfe nebeneinander.
    public var buttonGap: CGFloat { headerBlocks }
    /// Logofeld zu Text in der Senderzeile.
    public var logoToText: CGFloat { widthClass == .tv ? Spacing.s32 : Spacing.s16 }
    /// Zeile, Innenabstand oben und unten.
    public var rowInnerVertical: CGFloat { widthClass == .tv ? Spacing.s16 : Spacing.s12 }

    /// Chip-Maße: Höhe, Innenabstand, Abstand zwischen Chips.
    public struct Chip: Equatable, Sendable {
        public let height: CGFloat
        public let inset: CGFloat
        public let gap: CGFloat
    }

    public var chip: Chip {
        widthClass == .tv
            ? Chip(height: 56, inset: Spacing.s24, gap: Spacing.s16)
            : Chip(height: 32, inset: Spacing.s12, gap: Spacing.s8)
    }
}
