import Testing
import CoreGraphics
@testable import IPTVDesignSystem

/// Rechentest der Player-Maße (B-898 R9-1, Plan R9 §5, §7.3).
@Suite("Player — Maße (PlayerChromeMetrics)")
struct PlayerChromeMetricsTests {
    private static let widths: [CGFloat] = [375, 393, 402, 519.5, 520, 852, 820, 1180]

    @Test("Rand ist der Rand der Leinwand-Raster: 20 unter 520, sonst 32, Apple TV 80")
    func marginEqualsGrid() {
        for width in Self.widths {
            #expect(PlayerChromeMetrics(windowWidth: width).margin == GridMetrics(windowWidth: width).margin)
        }
        #expect(PlayerChromeMetrics(windowWidth: 375).margin == 20)
        #expect(PlayerChromeMetrics(windowWidth: 519.9).margin == 20)
        #expect(PlayerChromeMetrics(windowWidth: 520).margin == 32)
        #expect(PlayerChromeMetrics(windowWidth: 1920, isTV: true).margin == 80)
        #expect(PlayerChromeMetrics(windowWidth: 1920, isTV: true).verticalEdge == 60)
        #expect(PlayerChromeMetrics(windowWidth: 393).verticalEdge == 24)
    }

    @Test("Tabelle aus Plan 4.2 und 4.3: Knöpfe 44, Mitte 56 / 80 / 56 mit Abstand 48, Spur 4 und Knopf 16")
    func tableMatchesPlan() {
        for width in [CGFloat(375), 820] {
            let metrics = PlayerChromeMetrics(windowWidth: width)
            #expect(metrics.headerButtonDiameter == 44)
            #expect(metrics.headerButtonGap == 12)
            #expect([metrics.centerSecondary, metrics.centerPrimary] == [56, 80])
            #expect(metrics.centerSpacing == 48)
            #expect([metrics.pillHeight, metrics.pillHorizontalPadding, metrics.pillSymbolSpacing, metrics.pillGap] == [44, 16, 8, 8])
            #expect([metrics.trackHeight, metrics.knobDiameter, metrics.scrubberHitHeight] == [4, 16, 44])
            #expect(metrics.capsuleOutlineWidth == 1)
        }
        let tv = PlayerChromeMetrics(windowWidth: 1920, isTV: true)
        #expect([tv.pillHeight, tv.pillHorizontalPadding, tv.pillGap] == [56, 24, 16])
        #expect([tv.trackHeight, tv.knobDiameter] == [8, 32])
        #expect(tv.headerButtonGap == 24)
        #expect(tv.capsuleOutlineWidth == 2)
        #expect(PlayerChromeMetrics.sheetWidth == 340)
    }

    @Test("Markierung (R9-7, A2): Mindestbreite gleich Spurhöhe, 4 und Apple TV 8, auf der Skala")
    func segmentMarkMinimumWidth() {
        #expect(PlayerChromeMetrics(windowWidth: 393).segmentMarkMinWidth == 4)
        #expect(PlayerChromeMetrics(windowWidth: 820).segmentMarkMinWidth == 4)
        #expect(PlayerChromeMetrics(windowWidth: 1920, isTV: true).segmentMarkMinWidth == 8)
        for (width, isTV) in [(CGFloat(375), false), (1920, true)] {
            let metrics = PlayerChromeMetrics(windowWidth: width, isTV: isTV)
            #expect(metrics.segmentMarkMinWidth == metrics.trackHeight)
            #expect(metrics.scaleValues.contains(metrics.segmentMarkMinWidth))
        }
    }

    @Test("Plakatwerte und Mittelversatz stehen unverändert hier (R9-2)")
    func posterAndOffsetValuesAreUnchanged() {
        #expect(PlayerChromeMetrics.posterMinimumRowWidth == 500)
        #expect(PlayerChromeMetrics.posterMaxWidth == 56)
        #expect(PlayerChromeMetrics.posterAspect == 1.5)
        #expect(PlayerChromeMetrics.centerClusterVerticalOffset == -18)
    }

    @Test("Jeder Wert liegt auf der Abstandsskala oder ist ein Vielfaches von 4")
    func everyValueIsOnScaleOrFourMultiple() {
        for (width, isTV) in [(CGFloat(375), false), (393, false), (820, false), (1180, false), (1920, true)] {
            for value in PlayerChromeMetrics(windowWidth: width, isTV: isTV).scaleValues {
                #expect(value.truncatingRemainder(dividingBy: 4) == 0, "\(value) bei \(width)")
            }
        }
        // Die Abstände (nicht die Größen) liegen auf der Skala.
        let phone = PlayerChromeMetrics(windowWidth: 393)
        let gaps = [phone.headerButtonGap, phone.centerSpacing, phone.pillHorizontalPadding, phone.pillSymbolSpacing, phone.pillGap]
        for gap in gaps + [PlayerChromeMetrics.sheetGap] {
            #expect(Spacing.isOnScale(gap), "\(gap)")
        }
    }

    @Test("Blätter (R9-3): Oberkante 56, Innenrand und Spaltenabstand 24, Knopf 32 mit Trefferfläche 44")
    func sheetFrameValues() {
        #expect(PlayerChromeMetrics.sheetWidth == 340)
        #expect(PlayerChromeMetrics.sheetTopInset == 56)
        #expect(PlayerChromeMetrics.sheetEdge == 24)
        #expect(PlayerChromeMetrics.sheetColumnGap == 24)
        #expect(PlayerChromeMetrics.sheetCloseDiameter == 32)
        #expect(PlayerChromeMetrics.sheetTouchTarget == 44)
        // Innenrand und Spaltenabstand liegen auf der Abstandsskala; Knopf und Trefferfläche sind Vielfache von 4.
        for gap in [PlayerChromeMetrics.sheetEdge, PlayerChromeMetrics.sheetColumnGap] {
            #expect(Spacing.isOnScale(gap), "\(gap)")
        }
        for size in [PlayerChromeMetrics.sheetCloseDiameter, PlayerChromeMetrics.sheetTouchTarget, PlayerChromeMetrics.sheetTopInset] {
            #expect(size.truncatingRemainder(dividingBy: 4) == 0, "\(size)")
        }
        // Der Innenrand des Blatts ist nicht der Rand der Bedienung (20 / 32), sondern fest.
        #expect(PlayerChromeMetrics.sheetEdge == PlayerChromeMetrics(windowWidth: 393).verticalEdge)
    }

    @Test("Blatt-Platzregel: neben dem Blatt bleibt Platz bei 852, 820 und 1180, nicht bei 375, 393 und 402")
    func sheetRule() {
        let margins: [CGFloat: CGFloat] = [375: 20, 393: 20, 402: 20, 852: 32, 820: 32, 1180: 32]
        let fitting: Set<CGFloat> = [852, 820, 1180]
        for (width, margin) in margins {
            let metrics = PlayerChromeMetrics(windowWidth: width)
            #expect(metrics.infoBlockWidthBesideSheet == width - margin - 340 - 48, "\(width)")
            #expect(metrics.infoBlockFitsBesideSheet == fitting.contains(width), "\(width)")
        }
    }

    @Test("Die Platzregel nimmt den Rand aus derselben Quelle: an der Schwelle 520 springt der Rand, die Regel folgt (F4)")
    func sheetRuleUsesTheSameMargin() {
        // Gerade unter 520 gilt Rand 20, ab 520 Rand 32 — bei 1 pt mehr Breite verliert die Restbreite netto 11 pt.
        let below = PlayerChromeMetrics(windowWidth: 519)
        let above = PlayerChromeMetrics(windowWidth: 520)
        #expect(below.infoBlockWidthBesideSheet - above.infoBlockWidthBesideSheet == CGFloat(11))
        // Die Schwelle der Regel selbst: 160 Restbreite.
        let threshold = 160 + 340 + 48 + 32
        #expect(PlayerChromeMetrics(windowWidth: CGFloat(threshold)).infoBlockFitsBesideSheet)
        #expect(!PlayerChromeMetrics(windowWidth: CGFloat(threshold) - 1).infoBlockFitsBesideSheet)
    }

    @Test("Rechter Einzug des unteren Blocks: Rand ohne Blatt, Blatt plus Lücke mit Blatt, Rand wenn kein Platz")
    func trailingInset() {
        let wide = PlayerChromeMetrics(windowWidth: 852)
        #expect(wide.infoBlockTrailingInset(isSheetOpen: false) == 32)
        #expect(wide.infoBlockTrailingInset(isSheetOpen: true) == 388)
        let narrow = PlayerChromeMetrics(windowWidth: 393)
        #expect(narrow.infoBlockTrailingInset(isSheetOpen: true) == 20)
    }

    @Test("Apple-TV-Takt (R9-4): Chip-Reihe 64 über dem Rand, Spulleiste 160, Live-Zeile auf demselben Platz, Kopf 60")
    func tvRhythm() {
        let tv = PlayerChromeMetrics(windowWidth: 1920, isTV: true)
        #expect(tv.chipRowBottomInset == 64)
        #expect(tv.scrubberToChipRowGap == 40)
        #expect(tv.scrubberBottomInset == CGFloat(64 + 56 + 40))
        #expect(tv.scrubberBottomInset == 160)
        #expect(tv.scrubberToTimeRowGap == 16)
        #expect(tv.liveRowBottomInset == tv.scrubberBottomInset)
        #expect(tv.headerTopInset == 60)
        #expect(tv.zapCardBottomInset == 60)
        #expect(tv.liveRowHeight == 112)
        #expect(tv.zapCardInsets.horizontal == 32 && tv.zapCardInsets.vertical == 24)
    }

    @Test("Apple-TV-Takt hängt an der Chip-Höhe und den Abständen: Änderung eines Teils verschiebt die Spulleiste mit")
    func tvRhythmIsDerived() {
        let tv = PlayerChromeMetrics(windowWidth: 1920, isTV: true)
        // Unterkante der Zeitzeile über der Chip-Reihe: genau `scrubberToChipRowGap`, unabhängig von festen Zahlen.
        let chipTopFromBottom = tv.chipRowBottomInset + tv.pillHeight
        #expect(tv.scrubberBottomInset - chipTopFromBottom == tv.scrubberToChipRowGap)
        // Die Live-Zeile folgt der Spulleiste, nicht einer eigenen Zahl.
        #expect(tv.liveRowBottomInset - chipTopFromBottom == tv.scrubberToChipRowGap)
        // Auf dem iPhone gilt dieselbe Rechnung mit den Maßen der Klasse (Chip 44): kein Apple-TV-Sonderwert.
        let phone = PlayerChromeMetrics(windowWidth: 393)
        #expect(phone.scrubberBottomInset == phone.chipRowBottomInset + phone.pillHeight + phone.scrubberToChipRowGap)
    }

    @Test("Apple TV, Kopf und Panels (R9-4): Statussymbol 56, Plakat 80 × 120, Innenrand 48, Zeilen 24 / 12")
    func tvHeaderAndPanelValues() {
        #expect(PlayerChromeMetrics.tvStatusBoxSize == 56)
        #expect(PlayerChromeMetrics.tvPosterSize == CGSize(width: 80, height: 120))
        #expect(PlayerChromeMetrics.tvHeaderSpacing == 20)
        #expect(PlayerChromeMetrics.tvPanelPadding == 48)
        #expect(PlayerChromeMetrics.tvPanelColumnGap == 64)
        #expect(PlayerChromeMetrics.tvPanelRowGap == 12)
        #expect(PlayerChromeMetrics.tvPanelRowInsets.horizontal == 24 && PlayerChromeMetrics.tvPanelRowInsets.vertical == 12)
        #expect(PlayerChromeMetrics.tvTrackPanelMaxWidth == 1000 && PlayerChromeMetrics.tvInfoPanelMaxWidth == 1200)
        // Abstände liegen auf der Skala; Größen sind Vielfache von 4. Die Zeilenhöhe (Text 29 plus 2 × 12) bleibt über 56.
        for gap in [PlayerChromeMetrics.tvHeaderSpacing, PlayerChromeMetrics.tvPanelPadding, PlayerChromeMetrics.tvPanelColumnGap,
                    PlayerChromeMetrics.tvPanelRowGap, PlayerChromeMetrics.tvPanelRowInsets.vertical,
                    PlayerChromeMetrics.tvPanelRowInsets.horizontal, PlayerChromeMetrics.tvHeaderTitleSpacing] {
            #expect(Spacing.isOnScale(gap), "\(gap)")
        }
        #expect(PlayerChromeMetrics.tvStatusBoxSize.truncatingRemainder(dividingBy: 4) == 0)
        // Panelbreite 1000 trägt drei Spalten mit Innenrand 48 und Lücke 64: je Spalte mindestens 250.
        let columns = (PlayerChromeMetrics.tvTrackPanelMaxWidth - 2 * PlayerChromeMetrics.tvPanelPadding
            - 2 * PlayerChromeMetrics.tvPanelColumnGap) / 3
        #expect(columns >= 250, "\(columns)")
    }

    @Test("Fokus der Kapsel (R9-5, Apple TV): Spalt 4, Amberring 4, Außenkante 2, alles auf der Skala oder benannter Ausnahme")
    func capsuleFocusValues() {
        let tv = PlayerChromeMetrics(windowWidth: 1920, isTV: true)
        #expect(tv.capsuleFocusGap == 4 && tv.capsuleFocusRing == 4 && tv.capsuleFocusEdge == 2)
        #expect(Spacing.isOnScale(tv.capsuleFocusGap))
        // Die Kontur der Kapsel bleibt breiter als eine Haarlinie nur auf dem Apple TV (2).
        #expect(tv.capsuleOutlineWidth == 2 && PlayerChromeMetrics(windowWidth: 393).capsuleOutlineWidth == 1)
    }

    @Test("Zustandsflächen (R9-5): Symbolfeld 48 / 96, Meldung höchstens 640 / 860, Ring 88 / 140, alles auf der Skala")
    func stateSurfaceValues() {
        let phone = PlayerChromeMetrics(windowWidth: 393)
        let tv = PlayerChromeMetrics(windowWidth: 1920, isTV: true)
        #expect(phone.stateSymbolSize == 48 && tv.stateSymbolSize == 96)
        #expect(phone.stateMessageMaxWidth == 640 && tv.stateMessageMaxWidth == 860)
        #expect(phone.countdownRingSize == 88 && tv.countdownRingSize == 140)
        #expect(phone.stateSpacing == 24 && tv.stateSpacing == 24)
        #expect(phone.stateButtonSpacing == 16 && tv.stateButtonSpacing == 24)
        #expect(phone.countdownContentSpacing == 20 && tv.countdownContentSpacing == 24)
        #expect(PlayerChromeMetrics.countdownCompactFactor == 0.62)
        // Die Textbreite der Meldung passt neben den seitlichen Mindestrand eines schmalen iPhones (375).
        #expect(375 - 2 * phone.stateSideInset > 0)
        // Das Radio-Feld wächst nicht mit dem Fenster, sondern hängt an der Plattform.
        #expect(PlayerChromeMetrics(windowWidth: 375).radioLogoField == 200)
        #expect(PlayerChromeMetrics(windowWidth: 1180).radioLogoField == 200)
        #expect(tv.radioLogoField == 360)
    }
}
