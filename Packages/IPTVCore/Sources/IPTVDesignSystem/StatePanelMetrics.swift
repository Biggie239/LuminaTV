import CoreGraphics

/// Maße der **Zustandsflächen** auf iPhone und iPad (B-898 R10a-4, Plan 4.2): PIN-Blatt, Sperrseite des
/// Bereichs-Tors und harte Sperrseite („Gesperrt“) — Symbol, Titel, Text, Knöpfe in einer zentrierten Spalte.
/// Reine Maßquelle ohne Verhalten; die Ansichten behalten ihren Aufbau (Annahme A3: keine gemeinsame Ansicht,
/// damit der Diff an der Sicherheitsgrenze klein bleibt). Wird in R10a-6 (Lokal löschen, Reset-Fortschritt,
/// Speicher nicht verfügbar, Startfehler, Quellenwechsel) wiederverwendet.
///
/// Seit R10b-3b hält der Unterbereich `AppleTV` die tvOS-Werte dieser vier Zustandsflächen (Reset-Fortschritt,
/// Speicher nicht verfügbar, Startfehler, Quellenwechsel); `resolved(tv:touch:)` wählt je Plattform.
///
/// Alle Werte entsprechen den bisherigen Zahlen in den Ansichten; es ändert sich kein Maß, nur der Ort.
public enum StatePanelMetrics {
    // MARK: - Spalte

    /// Lesebreite der Spalte: Auf dem iPad bleibt der Text in einer lesbaren Breite, die Spalte steht mittig.
    public static let readingWidth: CGFloat = 420 // raster-ausnahme: benannte Lesebreite der Zustandsflächen (R10a-4)

    /// Abstand zwischen Symbol, Titel, Text und Knöpfen einer Sperrseite: 16.
    public static let stackSpacing: CGFloat = Spacing.s16
    /// Abstand zwischen Kopf (Titel, Hinweis) und Eingabebereich im PIN-Blatt: 24.
    public static let sectionSpacing: CGFloat = Spacing.s24
    /// Titel zu Hinweis im PIN-Blatt: 8.
    public static let titleToHint: CGFloat = Spacing.s8
    /// Abstand der Elemente im Eingabebereich des PIN-Blatts (Meldung, Punkte, Feld, Knöpfe): 20.
    public static let entrySpacing: CGFloat = Spacing.s20
    /// Abstand zwischen zwei Knöpfen untereinander: 8.
    public static let actionSpacing: CGFloat = Spacing.s8
    /// Abstand der Zeilen im Wartehinweis und in der unteren Knopfleiste: 4.
    public static let tightSpacing: CGFloat = Spacing.s4

    // MARK: - Rand

    /// Rand der Sperrseiten: 24.
    public static let pageInset: CGFloat = Spacing.s24
    /// Rand des PIN-Blatts: 20.
    public static let sheetInset: CGFloat = Spacing.s20
    /// Innenabstand der unteren Knopfleiste (PIN vergessen? bei großer Schrift): 8.
    public static let barInset: CGFloat = Spacing.s8

    // MARK: - PIN-Feld

    /// Eckenradius des PIN-Felds: Eingabefeld und Karte, `Radius.card` (12) der Touch-Skala.
    public static let fieldRadius: CGFloat = Radius.touch.card
    /// Innenabstand des PIN-Felds oben und unten: 12.
    public static let fieldVerticalInset: CGFloat = Spacing.s12
    /// Innenabstand des PIN-Felds links und rechts: 16.
    public static let fieldHorizontalInset: CGFloat = Spacing.s16

    // MARK: - PIN-Punkte

    /// Durchmesser eines PIN-Punkts bei Standardschrift (die Ansicht skaliert ihn mit der Titel-Schrift): 16.
    public static let pinDotSide: CGFloat = Spacing.s16
    /// Strichstärke des Punkt-Umrisses. Gefüllt gegen Umriss trägt den Stand, nicht die Farbe.
    public static let pinDotStroke: CGFloat = 2 // raster-ausnahme: Linienstärke des Punkt-Umrisses, keine Abstandsskala

    // MARK: - Bedienfläche

    /// Mindesthöhe eines Textknopfs: die Mindest-Bedienfläche, 44.
    public static let minimumTargetHeight: CGFloat = ControlMetrics.phone.minTarget.height

    // MARK: - Apple TV (B-898 R10b-3b)

    /// Wählt das Maß der laufenden Plattform: auf Apple TV den tvOS-Wert, sonst den von iPhone und iPad.
    /// Die einzige Plattformweiche der Maße; die Ansichten brauchen kein eigenes `#if`.
    public static func resolved(tv: CGFloat, touch: CGFloat) -> CGFloat {
        #if os(tvOS)
        tv
        #else
        touch
        #endif
    }

    /// Maße der Zustandsflächen auf dem Apple TV (Reset-Fortschritt, Speicher nicht verfügbar, Startfehler,
    /// Quellenwechsel). Gelten auf jeder Plattform als Wert; die Ansichten wählen sie nur auf tvOS. Wo die Ansichten
    /// für dieselbe Rolle verschiedene Zahlen hatten, steht je Zahl ein eigener Name — nichts ist vereinheitlicht.
    public enum AppleTV {
        /// Abstand von Symbol, Titel, Text und Knöpfen innerhalb einer Karte: 24.
        public static let stackSpacing: CGFloat = Spacing.s24
        /// Abstand der Blöcke in der Spalte des Reset-Fortschritts: 32.
        public static let progressColumnSpacing: CGFloat = Spacing.s32
        /// Abstand in den Fortschrittsansichten des Resets (Lauf, Notlöschen): 32.
        public static let progressSpacing: CGFloat = Spacing.s32
        /// Abstand der Zeilen im Text einer Karte (Speicher nicht verfügbar, Startfehler): 16.
        public static let textSpacing: CGFloat = Spacing.s16
        /// Abstand zweier Knöpfe untereinander: 16.
        public static let actionSpacing: CGFloat = Spacing.s16
        /// Abstand der Blöcke in der Spalte des Quellenwechsels: 24.
        public static let sourceSwitchColumnSpacing: CGFloat = Spacing.s24
        /// Seitenrand der schmalen Spalte (Reset-Fortschritt, Speicher nicht verfügbar): 32.
        public static let narrowColumnInset: CGFloat = Spacing.s32
        /// Seitenrand der Spalte nach Raster (Startfehler, Quellenwechsel): Rasterrand des Apple TV (80).
        public static var gridColumnInset: CGFloat { grid.margin }
        /// Rand oben und unten nach Raster (Startfehler, Quellenwechsel): sicherer Rand des Apple TV (60).
        public static var gridVerticalInset: CGFloat { grid.verticalMargin }
        /// Breite der Spalte: Fließtextbreite des Apple TV (860).
        public static var columnWidth: CGFloat { grid.readableTextWidth }
        /// Spaltenbreite des Quellenwechsels: unbegrenzt.
        public static let unboundedColumnWidth: CGFloat = .infinity

        // MARK: Jugendschutz Apple TV (B-898 R10b-4)

        /// Breite einer Taste im PIN-Ziffernfeld.
        public static let pinKeyWidth: CGFloat = 170 // raster-ausnahme: Tastenmaß des Ziffernfelds (R10b-4)
        /// Höhe einer Taste im PIN-Ziffernfeld.
        public static let pinKeyHeight: CGFloat = 108 // raster-ausnahme: Tastenmaß des Ziffernfelds (R10b-4)
        /// Durchmesser eines PIN-Punkts.
        public static let pinDotSide: CGFloat = 30 // raster-ausnahme: Punktmaß des PIN-Felds (R10b-4)
        /// Strichstärke des Punkt-Umrisses.
        public static let pinDotStroke: CGFloat = 3 // raster-ausnahme: Linienstärke, keine Abstandsskala (R10b-4)
        /// Größte Breite der PIN-Spalte.
        public static let pinColumnMaxWidth: CGFloat = 1100 // raster-ausnahme: Spaltenbreite des PIN-Felds (R10b-4)
        /// Mindesthöhe des Meldungsplatzes, damit das Ziffernfeld nicht springt.
        public static let pinStatusMinHeight: CGFloat = 84 // raster-ausnahme: fester Platz für Meldung und Wartezeit (R10b-4)
        /// Größte Breite der Knopfzeile auf Sperrseiten (Tor und harte Sperrseite).
        public static let gateActionsMaxWidth: CGFloat = 720 // raster-ausnahme: Knopfbreite der Sperrseiten (R10b-4)
        /// Seitenrand der Sperrseiten.
        public static let gateHorizontalInset: CGFloat = 160 // raster-ausnahme: Seitenrand der Sperrseiten (R10b-4)

        /// Alle Abstände und Ränder auf der Abstandsskala; ein Test hält sie dort.
        public static let spacings: [CGFloat] = [
            stackSpacing, progressColumnSpacing, progressSpacing, textSpacing, actionSpacing,
            sourceSwitchColumnSpacing, narrowColumnInset
        ]

        private static var grid: GridMetrics { GridMetrics(windowWidth: 0, isTV: true) }
    }

    /// Alle Abstände und Ränder dieser Quelle; ein Test hält sie auf der Abstandsskala.
    public static let spacings: [CGFloat] = [
        stackSpacing, sectionSpacing, titleToHint, entrySpacing, actionSpacing, tightSpacing,
        pageInset, sheetInset, barInset, fieldVerticalInset, fieldHorizontalInset, pinDotSide
    ]
}
