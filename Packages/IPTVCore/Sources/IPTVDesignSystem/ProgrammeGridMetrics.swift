import CoreGraphics

/// Maße des Programm-Rasters (B-898 R8b-1, Plan 7.1) als reine Rechnung.
///
/// Die Klasse kommt aus der **verfügbaren Rasterbreite** und der Schwelle 700 (`LogoFieldClass(gridWidth:)`,
/// B-878, Fassung 2 F4), nie aus der Fensterbreite oder der Size Class. Die Zahlen der Tabelle sind
/// **Basismaße bei Standardschrift**: Spurhöhe und Zeitleiste wachsen auf iPhone und iPad mit der Schrift
/// (`laneHeight(textScale:isAccessibilitySize:)`), die Senderspalte ab Bedienungshilfe-Größen um ein Viertel.
///
/// Benannte Ausnahmen, die **nicht** hier stehen (Plan 7.1): Punkte je Minute (Zeitmaßstab, `EPGGridMetrics`),
/// die Schwelle 700 (`LogoFieldMetrics.gridRegularThreshold`), die Strichlängen der Zeitleiste und die
/// Breite der Jetzt-Linie 2.
public struct ProgrammeGridMetrics: Equatable, Sendable {
    public let fieldClass: LogoFieldClass

    public init(fieldClass: LogoFieldClass) {
        self.fieldClass = fieldClass
    }

    /// Klasse nach der verfügbaren Rasterbreite (Schwelle 700).
    public init(gridWidth: CGFloat, isTV: Bool = false) {
        self.init(fieldClass: LogoFieldClass(gridWidth: gridWidth, isTV: isTV))
    }

    private var isTV: Bool { fieldClass == .tv }

    // MARK: - Basismaße (Plan 7.1)

    /// Senderspalte: 84 (iPhone schmal), 120 (ab 700), 300 (Apple TV).
    public var columnWidth: CGFloat {
        switch fieldClass {
        case .small: 84
        case .regular: 120
        case .tv: 300
        }
    }

    /// Spurhöhe: 72, 80, 116.
    public var laneHeight: CGFloat {
        switch fieldClass {
        case .small: 72
        case .regular: 80
        case .tv: 116
        }
    }

    /// Höhe der Zeitleiste: 28, 28, 52.
    public var headerHeight: CGFloat {
        isTV ? 52 : 28
    }

    /// Logofeld der Senderspalte: Rolle Kompakt (60 × 40, 72 × 48, 96 × 64).
    public var logoField: CGSize {
        LogoFieldMetrics.field(role: .compact, class: fieldClass)
    }

    /// Zellradius: Radius mittel (8, Apple TV 16). Der Fokusring des Apple TV folgt demselben Wert.
    public var cellRadius: CGFloat {
        (isTV ? Radius.tv : Radius.touch).medium
    }

    /// Balkenhöhe der laufenden Zelle: 4 (Apple TV 8).
    public var barHeight: CGFloat {
        isTV ? Spacing.progressBarTV : Spacing.progressBar
    }

    // MARK: - Innenmaße der Zelle

    /// Abstand der Zelle zu ihren Nachbarn je Seite: Haarlinie (Apple TV 4, damit der Fokusring die Nachbarn nicht berührt).
    public var cellInsetHorizontal: CGFloat {
        isTV ? Spacing.s4 : Spacing.hairline
    }

    /// Abstand der Zelle zur Spurkante oben und unten: 4 (Apple TV 8).
    public var cellInsetVertical: CGFloat {
        isTV ? Spacing.s8 : Spacing.s4
    }

    /// Innenabstand des Titels links und rechts: 8.
    public var labelInsetHorizontal: CGFloat { Spacing.s8 }

    /// Innenabstand des Titels oben: 4 (Apple TV 8).
    public var labelInsetVertical: CGFloat {
        isTV ? Spacing.s8 : Spacing.s4
    }

    /// Abstand zwischen Titel und Zeitzeile: 4.
    public var labelLineSpacing: CGFloat { Spacing.s4 }

    /// Abstand des Balkens zum Zellrand (unten und seitlich): 8.
    public var barInset: CGFloat { Spacing.s8 }

    /// Durchmesser des Punkts am Kopf der Jetzt-Linie: 8 (Apple TV 12), wie der rote Punkt der Senderzeile.
    public var nowDotSize: CGFloat {
        isTV ? Spacing.s12 : Spacing.s8
    }

    /// Haftversatz des Titels einer laufenden oder fokussierten Zelle: Er folgt dem linken Rand des sichtbaren Rasters
    /// (`scrollEdge`: Breite der Senderspalte), solange die Zelle ihn überragt, höchstens aber bis `reserve` vor dem
    /// Zellende. Eine Stelle für die Ansicht (`visualEffect`) und den Messtest.
    public static func stickyLabelOffset(scrollEdge: CGFloat, cellMinX: CGFloat, cellWidth: CGFloat, reserve: CGFloat) -> CGFloat {
        min(max(0, scrollEdge - cellMinX), max(0, cellWidth - reserve))
    }

    /// Innenabstand der Senderspalte (Name links und rechts): 4.
    public var channelNameInset: CGFloat { Spacing.s4 }

    // MARK: - Restzeit in der laufenden Zelle (Vorrang vor der Zeitspanne)

    /// Was die Zeitzeile einer **laufenden** Zelle zeigt. **Die Restzeit hat Vorrang** (Nutzerentscheid zu PR #814):
    /// Sie steht in jeder laufenden Zelle, in der überhaupt Text Platz hat; bei Platzmangel entfällt zuerst die
    /// Zeitspanne, danach „noch“, zuletzt die ganze Zeile.
    public enum RemainingTimeLevel: Int, Comparable, Equatable, Sendable {
        /// Nichts passt (Zelle schmaler als die Kurzform).
        case none
        /// Kurzform „5 Min“.
        case shortRemaining
        /// „noch 5 Min.“
        case remaining
        /// „noch 5 Min.“ gefolgt von der Zeitspanne.
        case remainingAndRange

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// **Eine Breitenentscheidung für Textstufe und Haftversatz**: Breite der Zeile, die eine
    /// Stufe braucht — Text plus Innenabstand bei Standardschrift (12 pt, halbfett; Apple TV 25 pt), mal Schriftfaktor.
    /// Der Faktor ist der der **Schriftrolle der Zeile** (`.caption`, nicht `.body`) und wird nicht nach oben geklemmt;
    /// nur so trägt die Breite die tatsächliche Textbreite bei den größten Schriftstufen. Auf dem Apple TV gibt es
    /// keine Dynamic-Type-Stufen (Faktor 1). Die Stufe „Zeitspanne“ zählt nicht: Sie steht hinten und darf abgeschnitten sein.
    public func remainingStageWidth(for level: RemainingTimeLevel, textScale: CGFloat = 1) -> CGFloat { // raster-ausnahme: Standardfaktor der Skalierung
        let scale = isTV ? 1 : max(textScale, 1)
        switch level {
        case .none: return 0
        case .shortRemaining: return (isTV ? 150 : 72) * scale
        case .remaining, .remainingAndRange: return (isTV ? 216 : 104) * scale
        }
    }

    /// Stufe einer laufenden Zelle nach ihrer Breite. Benannte Rasterausnahme (Plan 7.2: Mindestbreite der Restzeit);
    /// vorher 150 für „Zeitspanne und Restzeit“. Die Reihenfolge in der Zeile ist Restzeit zuerst, damit der haftende
    /// Titel sie auch dann zeigt, wenn nur das Zellende sichtbar ist.
    public func remainingTimeLevel(cellWidth: CGFloat, textScale: CGFloat = 1) -> RemainingTimeLevel { // raster-ausnahme: Standardfaktor der Skalierung
        let scale = isTV ? 1 : max(textScale, 1)
        let rangeWidth: CGFloat = (isTV ? 375 : 180) * scale
        if cellWidth >= rangeWidth { return .remainingAndRange }
        if cellWidth >= remainingStageWidth(for: .remaining, textScale: textScale) { return .remaining }
        if cellWidth >= remainingStageWidth(for: .shortRemaining, textScale: textScale) { return .shortRemaining }
        return .none
    }

    /// Platz, den der haftende Titel am Zellende mindestens behält — **aus derselben Breite wie die Textstufe**: Hat die
    /// Zelle eine Restzeit-Stufe, ist es die Breite dieser Stufe bei der aktuellen Schrift. Bleibt von der Zelle
    /// mindestens so viel sichtbar, steht die Restzeit vollständig im sichtbaren Ausschnitt; bleibt weniger, steht
    /// sie am Zellende (Ende des Textes sichtbar) und der Versatz springt nicht. Ohne Restzeit-Stufe (kommende,
    /// fokussierte Zelle, oder laufend ohne Platz für Text) gilt die Titelreserve: 104 mal Schriftfaktor
    /// (Apple TV 320, dort sind die Schriften größer und der fokussierte Titel soll lesbar bleiben).
    /// Die Aufrufer übergeben `nil`, wenn die Zelle keine Restzeit trägt.
    public func stickyLabelReserve(level: RemainingTimeLevel?, textScale: CGFloat = 1) -> CGFloat { // raster-ausnahme: Standardfaktor der Skalierung
        if let level, level != .none { return remainingStageWidth(for: level, textScale: textScale) }
        return isTV ? 320 : 104 * max(textScale, 1)
    }

    // MARK: - Skalierung mit der Schrift (nur iPhone und iPad)

    /// Schrift-Skalierung mit Deckel: 1,6 im Normalbereich, 3,2 ab Bedienungshilfe-Größen. Auf dem Apple TV
    /// gibt es keine Dynamic-Type-Stufen; dort bleibt es bei 1.
    public func clampedTextScale(_ textScale: CGFloat, isAccessibilitySize: Bool) -> CGFloat {
        guard !isTV else { return 1 }
        return min(max(textScale, 1), isAccessibilitySize ? 3.2 : 1.6)
    }

    /// Spurhöhe mit der Schrift: Basis mal Skalierung, gerundet.
    public func laneHeight(textScale: CGFloat, isAccessibilitySize: Bool) -> CGFloat {
        (laneHeight * clampedTextScale(textScale, isAccessibilitySize: isAccessibilitySize)).rounded()
    }

    /// Höhe der Zeitleiste mit der Schrift: Basis mal Skalierung (höchstens 2), gerundet. Der Deckel 1,8 aus dem
    /// alten Raster ließ die Zeitbeschriftung bei der größten Schriftstufe 1,3 pt über die Leiste ragen
    /// (Messtest R8b-1, 699/700 pt, F4); bei 2 passt sie.
    public func headerHeight(textScale: CGFloat, isAccessibilitySize: Bool) -> CGFloat {
        (headerHeight * min(clampedTextScale(textScale, isAccessibilitySize: isAccessibilitySize), 2)).rounded()
    }

    /// Breite der Senderspalte: ab Bedienungshilfe-Größen ein Viertel mehr (Name in zwei Zeilen).
    public func columnWidth(isAccessibilitySize: Bool) -> CGFloat {
        columnWidth * (isAccessibilitySize && !isTV ? 1.25 : 1)
    }
}
