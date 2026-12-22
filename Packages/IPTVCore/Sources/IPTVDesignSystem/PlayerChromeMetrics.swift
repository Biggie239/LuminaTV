import CoreGraphics

/// Maße der Player-Bedienung als reine Rechnung (B-898 R9-1, Plan R9 §4.2, §4.3, §5). Kein Rendering, keine
/// Umgebung: gemessene Breite und Plattform hinein, Maße heraus. Der Name `PlayerControlsMetrics` ist durch B-907
/// belegt (Meldung des unteren Bedienblocks an die Überspringen-Ebene).
///
/// **Die Breite ist die gemessene Breite der Bedienung** (Overlay bzw. Fenster), nie die Size Class (iPad-Fenster,
/// iPhone Duo). Rand, Klasse und Knopfmaße kommen aus `GridMetrics` und `ControlMetrics`; hier stehen nur die
/// Player-eigenen Werte. Jeder Wert liegt auf der Abstandsskala oder ist als benannte Ausnahme markiert.
public struct PlayerChromeMetrics: Equatable, Sendable {
    public let windowWidth: CGFloat
    public let isTV: Bool

    public init(windowWidth: CGFloat, isTV: Bool = false) {
        self.windowWidth = windowWidth
        self.isTV = isTV
    }

    private var grid: GridMetrics { GridMetrics(windowWidth: windowWidth, isTV: isTV) }

    /// Knopfmaße der Klasse: iPhone (unter 520), iPad, Apple TV.
    public var controls: ControlMetrics {
        switch grid.widthClass {
        case .s: .phone
        case .m, .l, .xl: .pad
        case .tv: .tv
        }
    }

    // MARK: - Ränder

    /// Rand links und rechts: 20 unter 520 pt, sonst 32 (Apple TV 80). Dieselbe Quelle wie jede Leinwand-Fläche
    /// (`GridMetrics.margin`) — auch die Blatt-Platzregel liest sie (Fassung 2, F4).
    public var margin: CGFloat { grid.margin }

    /// Rand oben und unten über dem sicheren Bereich: 24 (Apple TV 60 wie `GridMetrics.verticalMargin`).
    public var verticalEdge: CGFloat { isTV ? grid.verticalMargin : Spacing.s24 }

    // MARK: - Kopfzeile

    /// Runde Glasknöpfe der Kopfzeile (Schließen, Bildformat, Bild-in-Bild): 44 (Apple TV 64).
    public var headerButtonDiameter: CGFloat { controls.glassCircle }
    /// Abstand zwischen Knöpfen: 12 (Apple TV 24).
    public var headerButtonGap: CGFloat { isTV ? Spacing.s24 : Spacing.s12 }

    // MARK: - Mittelgruppe (nur iPhone und iPad)

    /// Nebenknopf (±10 Sekunden): 56.
    public var centerSecondary: CGFloat { controls.playerSecondary }
    /// Hauptknopf (Wiedergabe/Pause, Lade-Rad im selben Kreis): 80.
    public var centerPrimary: CGFloat { controls.playerPrimary }
    /// Abstand in der Mittelgruppe: 48 (Annahme A6; die heutigen 56 liegen nicht auf der Skala).
    public var centerSpacing: CGFloat { Spacing.s48 }

    // MARK: - Pillen und Chips

    /// Höhe einer Pille bzw. eines Chips der Steuerung: 44 (Apple TV 56).
    public var pillHeight: CGFloat { isTV ? Self.tvChipHeight : controls.minTarget.height }
    /// Innenabstand links und rechts: 16 (Apple TV 24).
    public var pillHorizontalPadding: CGFloat { isTV ? Spacing.s24 : Spacing.s16 }
    /// Symbol zu Text: 8.
    public var pillSymbolSpacing: CGFloat { Spacing.s8 }
    /// Abstand zwischen Pillen: 8 (Apple TV 16).
    public var pillGap: CGFloat { isTV ? Spacing.s16 : Spacing.s8 }

    /// Chip-Höhe auf dem Apple TV (Plan 4.4): Vielfaches von 4, nicht auf der Abstandsskala.
    static let tvChipHeight: CGFloat = 56 // raster-ausnahme: Chip-Höhe Apple TV 56 (Plan 4.4)

    // MARK: - Plakat der Titelzeile und optischer Versatz (Werte unverändert aus `PhonePlayerOverlay`, B-668, B-533)

    /// Ab dieser Zeilenbreite passt das Plakat: Im Querformat misst der Block mindestens 600 pt, im Hochformat höchstens
    /// rund 390 pt; der Wert trennt beide Lagen ohne Größenklasse.
    public static let posterMinimumRowWidth: CGFloat = 500 // raster-ausnahme: Zeilenbreite, ab der das Plakat passt (B-668)
    /// Deckel der Plakatbreite, die mit der Schrift wächst.
    public static let posterMaxWidth: CGFloat = 56 // raster-ausnahme: Plakatbreite-Deckel (B-668)
    /// Seitenverhältnis des Plakats (Hochformat 2:3).
    public static let posterAspect: CGFloat = 1.5 // raster-ausnahme: Seitenverhältnis 2:3, keine Abstandsangabe
    /// Die Mittelgruppe sitzt „leicht über der Mitte“ (Handoff `translate(-50%,-58%)`): optischer Versatz nach oben.
    public static let centerClusterVerticalOffset: CGFloat = -18 // raster-ausnahme: optischer Versatz der Mittelgruppe, kein Abstand

    // MARK: - Spulleiste

    /// Spur: 4 (Apple TV 8), flaches Amber ohne Verlauf.
    public var trackHeight: CGFloat { isTV ? Spacing.progressBarTV : Spacing.progressBar }
    /// Mindestbreite einer Markierung auf der Spur (R9-7, Annahme A2): gleich der Spurhöhe, 4 (Apple TV 8). Ein 5-Sekunden-Intro
    /// in einer langen Folge wäre sonst unter einem Punkt breit und verschwände.
    public var segmentMarkMinWidth: CGFloat { trackHeight }
    /// Knopf der Spulleiste: 16, weiß (Apple TV 32).
    public var knobDiameter: CGFloat { isTV ? Spacing.s32 : Spacing.s16 }
    /// Trefferhöhe der Spulleiste: 44 (Apple TV 64).
    public var scrubberHitHeight: CGFloat { controls.minTarget.height }
    /// Feine Kontur der Kapsel „Überspringen“ (N7): Haarlinie 1 (Apple TV 2).
    public var capsuleOutlineWidth: CGFloat { isTV ? Spacing.hairlineTV : Spacing.hairline }
    /// Fokus der Kapsel auf dem Apple TV (R9-5): von innen nach außen ein dunkler Spalt (4), der Amberring (4,
    /// `Spacing.focusRing`) und eine dunkle Außenkante (2). Alles liegt **außerhalb** der Kapsel, die dunkle Kontur bleibt sichtbar.
    public var capsuleFocusGap: CGFloat { Spacing.s4 }
    public var capsuleFocusRing: CGFloat { Spacing.focusRing }
    public var capsuleFocusEdge: CGFloat { Spacing.hairlineTV }

    // MARK: - Blätter (iPhone, iPad)

    /// Breite der Blätter (Wiedergabe, Sender, Sendungs-Info): 340 (Annahme A5, auch auf dem iPad).
    public static let sheetWidth: CGFloat = 340 // raster-ausnahme: Blattbreite 340 (Handoff #11b)
    /// Lücke zwischen dem eingerückten Info-Block und dem Blatt: 48.
    public static let sheetGap: CGFloat = Spacing.s48
    /// Mindestbreite, ab der der untere Info-Block neben einem offenen Blatt Platz hat (B-890).
    public static let minimumInfoWidthBesideSheet: CGFloat = 160 // raster-ausnahme: Mindestbreite 160 (B-890)

    /// Oberkante der Blätter: Der Kopf beginnt 56 pt unter der Oberkante (unter Statusleiste und Schließen-Knopf der Bedienung).
    public static let sheetTopInset: CGFloat = 56 // raster-ausnahme: Oberkante der Blätter 56 (Handoff #11b), nicht auf der Skala
    /// Innenrand der Blätter links, rechts und unten: 24 (R9-3, vorher unten 22).
    public static let sheetEdge: CGFloat = Spacing.s24
    /// Abstand zwischen den Spalten „Audio“ und „Untertitel“: 24.
    public static let sheetColumnGap: CGFloat = Spacing.s24
    /// Sichtbarer Durchmesser des runden Schließen-Knopfes im Kopf der Blätter: 32.
    public static let sheetCloseDiameter: CGFloat = Spacing.s32
    /// Trefferfläche des Schließen-Knopfes und Mindesthöhe einer Zeile im Blatt: 44 (`ControlMetrics.minTarget`).
    public static let sheetTouchTarget: CGFloat = ControlMetrics.phone.minTarget.height

    /// Breite, die dem Info-Block neben einem offenen Blatt bleibt. Der linke Rand ist der Rand der Bedienung; rechts
    /// stehen Blatt und Lücke. **Die Regel rechnet mit demselben Rand wie die Bedienung** (vorher feste 24 pt).
    public var infoBlockWidthBesideSheet: CGFloat {
        windowWidth - margin - Self.sheetWidth - Self.sheetGap
    }

    /// Ob neben einem offenen Blatt noch Platz für den unteren Info-Block bleibt; sonst tritt er zurück (B-890).
    public var infoBlockFitsBesideSheet: Bool {
        infoBlockWidthBesideSheet >= Self.minimumInfoWidthBesideSheet
    }

    /// Rechter Einzug des unteren Blocks: Rand; bei offenem Blatt mit Platz Blattbreite plus Lücke.
    public func infoBlockTrailingInset(isSheetOpen: Bool) -> CGFloat {
        isSheetOpen && infoBlockFitsBesideSheet ? Self.sheetWidth + Self.sheetGap : margin
    }

    // MARK: - Apple TV: Kopf (R9-4, Plan 4.3; Ist-Maße aus Phase A: Statussymbol 52, Titel 34, Rand oben 56)

    /// Kopfzeile: Abstand zwischen Statussymbol, Plakat bzw. Logofeld und Titelspalte: 20.
    public static let tvHeaderSpacing: CGFloat = Spacing.s20
    /// Statussymbol im Glas-Rechteck (Radius „mittel“ 16): 56 (vorher 52).
    public static let tvStatusBoxSize: CGFloat = 56 // raster-ausnahme: Kantenlänge des Statussymbols 56 (Plan 4.3), Vielfaches von 4
    /// Plakat der Kopfzeile bei Film und Serie: 80 × 120, Radius „Karte“.
    public static let tvPosterSize = CGSize(width: 80, height: 120) // raster-ausnahme: Plakatmaß 80 × 120 (Plan 4.3, B-533)
    /// Abstand zwischen Titel und zweiter Zeile der Kopfzeile: 8 (die Skala des Apple TV beginnt bei 8).
    public static let tvHeaderTitleSpacing: CGFloat = Spacing.s8

    // MARK: - Apple TV: senkrechter Takt (R9-4: gleicht die Startwerte mit den Ist-Maßen ab)

    /// Abstand der Chip-Reihe zum unteren Rand: 64 (Ist 64).
    public var chipRowBottomInset: CGFloat { Spacing.s64 }
    /// Abstand zwischen Spulleiste und Chip-Reihe: 40. Ist 46,5 mit Chips von 59,5; der Plan gilt (Zielbild 4.3).
    public var scrubberToChipRowGap: CGFloat { Spacing.s40 }
    /// Abstand der Spulleiste zum unteren Rand: Chip-Reihe samt Abstand darüber, also 64 + 56 + 40 = 160 (Ist 170, feste
    /// Zahl). **Das Maß gilt für die Unterkante der Zeitzeile unter der Spur.**
    public var scrubberBottomInset: CGFloat { chipRowBottomInset + pillHeight + scrubberToChipRowGap }
    /// Abstand zwischen Spur und Zeitzeile: 16 (Ist 14).
    public var scrubberToTimeRowGap: CGFloat { Spacing.s16 }
    /// Die Live-Zeile steht dort, wo bei Film und Serie die Spulleiste steht: gleicher Abstand zum unteren Rand
    /// (vorher ein fester Wert 132 im sicheren Bereich, rund 204 vom Bildrand).
    public var liveRowBottomInset: CGFloat { scrubberBottomInset }
    /// Reservierte Höhe der Live-Zeile (Logofeld 96 plus Luft): Das Zielbild rechnet den Verlauf der Abdunklung damit,
    /// weil die Zeile nicht zur Bedienung gehört (eigene Ansicht, `PlayerZapBanner`).
    public var liveRowHeight: CGFloat { Spacing.s96 + Spacing.s16 }
    /// Oberkante der Kopfzeile: `verticalEdge` (60, Ist 56).
    public var headerTopInset: CGFloat { verticalEdge }
    /// Unterkante der Banner-Karte (Zap ohne Bedienung): `verticalEdge`, in der Fläche ohne sicheren Bereich gemessen.
    public var zapCardBottomInset: CGFloat { verticalEdge }
    /// Innenabstand der Banner-Karte: 32 waagerecht, 24 senkrecht (Ist 36 und 26).
    public var zapCardInsets: (horizontal: CGFloat, vertical: CGFloat) { (Spacing.s32, Spacing.s24) }

    // MARK: - Apple TV: Panels (R9-4, Plan 4.3)

    /// Innenrand der Panels: 48 (Ist 56).
    public static let tvPanelPadding: CGFloat = Spacing.s48
    /// Höchste Breite des Panels „Wiedergabe“ samt Innenrand (Ist 1000).
    public static let tvTrackPanelMaxWidth: CGFloat = 1000 // raster-ausnahme: Panelbreite „Wiedergabe“ 1000 (B-533)
    /// Höchste Breite des Panels „Info“ samt Innenrand (Ist 1200).
    public static let tvInfoPanelMaxWidth: CGFloat = 1200 // raster-ausnahme: Panelbreite „Info“ 1200 (B-533)
    /// Plakat im Info-Panel (Film, Serie): 200 × 300.
    public static let tvInfoPosterSize = CGSize(width: 200, height: 300) // raster-ausnahme: Plakatmaß im Info-Panel (B-533)
    /// Höchste Höhe des Lesebereichs im Info-Panel bei Live: 460 (Ist 460).
    public static let tvInfoReadingMaxHeight: CGFloat = 460 // raster-ausnahme: Lesebereich 460 (B-890)
    /// Abstand zwischen den Spalten des Panels „Wiedergabe“: 64.
    public static let tvPanelColumnGap: CGFloat = Spacing.s64
    /// Abstand zwischen Zeilen einer Spalte: 12 (Ist 10, nicht auf der Skala).
    public static let tvPanelRowGap: CGFloat = Spacing.s12
    /// Innenabstand einer Zeile im Panel: 24 waagerecht, 12 senkrecht (Ist 22 und 14).
    public static let tvPanelRowInsets: (horizontal: CGFloat, vertical: CGFloat) = (Spacing.s24, Spacing.s12)

    // MARK: - Zustandsflächen und Radio (R9-5, Plan 4.4)

    /// Symbolfeld der Fehleransicht und der Wartekarte: 48 (Apple TV 96). Das Symbol steht in einem festen Feld, nicht in
    /// freier Schriftgröße.
    public var stateSymbolSize: CGFloat { isTV ? Spacing.s96 : Spacing.s48 }
    /// Abstand zwischen Symbol, Meldung und Knöpfen der Zustandsflächen: 24.
    public var stateSpacing: CGFloat { Spacing.s24 }
    /// Abstand zwischen den beiden Knöpfen der Fehleransicht und des Countdowns: 16 (Apple TV 24).
    public var stateButtonSpacing: CGFloat { isTV ? Spacing.s24 : Spacing.s16 }
    /// Höchste Textbreite der Meldung: 640 (Apple TV 860).
    public var stateMessageMaxWidth: CGFloat { isTV ? Self.tvStateMessageMaxWidth : Self.stateMessageMaxWidthTouch }
    static let stateMessageMaxWidthTouch: CGFloat = 640 // raster-ausnahme: Textbreite der Zustandsmeldung 640 (Plan 4.4)
    static let tvStateMessageMaxWidth: CGFloat = 860 // raster-ausnahme: Textbreite der Zustandsmeldung Apple TV 860 (Plan 4.4)
    /// Seitlicher Mindestrand der Zustandsflächen: 32.
    public var stateSideInset: CGFloat { Spacing.s32 }

    /// Ring des Countdowns „Nächste Folge“: 88 (Apple TV 140); in flachen Fenstern die gedrängte Fassung (Faktor 0,62).
    public var countdownRingSize: CGFloat { isTV ? Self.tvCountdownRingSize : Self.countdownRingSizeTouch }
    static let countdownRingSizeTouch: CGFloat = 88 // raster-ausnahme: Ring des Countdowns 88 (B-604)
    static let tvCountdownRingSize: CGFloat = 140 // raster-ausnahme: Ring des Countdowns Apple TV 140 (B-604)
    /// Verkleinerung des Rings in der gedrängten Höhenstufe.
    public static let countdownCompactFactor: CGFloat = 0.62 // raster-ausnahme: Faktor der gedrängten Stufe (B-604), kein Abstand
    /// Abstand im Inhalt des Countdowns: 20 (Apple TV 24); gedrängt die Hälfte.
    public var countdownContentSpacing: CGFloat { isTV ? Spacing.s24 : Spacing.s20 }

    /// Feld des Radio-Logos: 200 (Apple TV 360). Das Logo steht frei darin (N8), ein Plättchen nur für sonst
    /// unsichtbare Logos; die Größe begrenzt der Schärfe-Deckel (`ChannelLogoLayout.maxUpscale`).
    public var radioLogoField: CGFloat { isTV ? Self.tvRadioLogoField : Self.radioLogoFieldTouch }
    static let radioLogoFieldTouch: CGFloat = 200 // raster-ausnahme: Logofeld der Radio-Fläche 200 (B-893)
    static let tvRadioLogoField: CGFloat = 360 // raster-ausnahme: Logofeld der Radio-Fläche Apple TV 360 (B-893)

    // MARK: - Prüfung

    /// Alle Abstände und Maße, die auf der Abstandsskala (oder als Vielfaches von 4) liegen müssen.
    var scaleValues: [CGFloat] {
        [headerButtonDiameter, headerButtonGap, centerSecondary, centerPrimary, centerSpacing, pillHeight,
         pillHorizontalPadding, pillSymbolSpacing, pillGap, trackHeight, segmentMarkMinWidth, knobDiameter, scrubberHitHeight,
         Self.sheetGap, chipRowBottomInset, scrubberToChipRowGap, scrubberToTimeRowGap, liveRowBottomInset, liveRowHeight,
         stateSymbolSize, stateSpacing, stateButtonSpacing, stateSideInset, countdownContentSpacing,
         Self.tvStatusBoxSize, Self.tvPanelPadding, Self.tvPanelColumnGap, Self.tvPanelRowGap, Self.tvHeaderSpacing]
    }
}
