import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// B-898 R1: Rechentests für das Raster (Plan 4.2 bis 4.4 und 4.9, Netz 2).
///
/// Geprüft wird die ungerundete Rechnung: Ränder symmetrisch, Karten plus Abstände plus Ränder
/// ergeben die Fensterbreite (Toleranz 0,01 pt), Reihen zeigen genau n + ½, Seitenverhältnisse
/// stimmen, und nach der Pixelrundung bleibt höchstens ein Pixel Abweichung.
@Suite("Leinwand — Raster (GridMetrics)")
struct GridMetricsTests {
    /// Alle Breiten aus 4.9 (iPhone, iPad, Duo, iPad-Fenster und Apple TV).
    private static let widths: [CGFloat] = [
        375, 393, 402, 430, 440, 626, 744, 768, 820, 834, 1024, 1112, 1180, 1194, 1210, 1366, 1376, 1920
    ]

    private static let tolerance: CGFloat = 0.01

    /// Das Apple TV ist 1920 breit; alle anderen Breiten sind Fenster auf iPhone oder iPad.
    private static func metrics(_ width: CGFloat) -> GridMetrics {
        GridMetrics(windowWidth: width, isTV: width == 1920)
    }

    // MARK: - Breitenklassen

    @Test("Breitenklassen: S unter 520, M bis 779, L bis 1099, XL ab 1100, TV unabhängig von der Breite")
    func widthClasses() {
        #expect(GridMetrics.widthClass(forWidth: 375) == .s)
        #expect(GridMetrics.widthClass(forWidth: 519.9) == .s)
        #expect(GridMetrics.widthClass(forWidth: 520) == .m)
        #expect(GridMetrics.widthClass(forWidth: 779.9) == .m)
        #expect(GridMetrics.widthClass(forWidth: 780) == .l)
        #expect(GridMetrics.widthClass(forWidth: 1099.9) == .l)
        #expect(GridMetrics.widthClass(forWidth: 1100) == .xl)
        #expect(GridMetrics.widthClass(forWidth: 1920) == .xl)
        #expect(GridMetrics.widthClass(forWidth: 1920, isTV: true) == .tv)
    }

    @Test("Spaltenzahlen im Plakat-Raster sind die heutigen aus B-815: 3, 4, 6, 6, 7")
    func posterGridColumnsMatchToday() {
        for width: CGFloat in [393, 626, 820, 1180] {
            let expected = [393: 3, 626: 4, 820: 6, 1180: 6][Int(width)]
            #expect(GridMetrics(windowWidth: width).posterGridColumns == expected, "\(width)")
        }
        #expect(GridMetrics(windowWidth: 1920, isTV: true).posterGridColumns == 7)
    }

    @Test("Ränder, Abstände und Hilfsspalten je Klasse (4.2)")
    func marginsGapsAndHelperColumns() {
        let phone = GridMetrics(windowWidth: 393)
        #expect(phone.margin == 20 && phone.columnGap == 12 && phone.helperColumns == 6)
        for width: CGFloat in [626, 820, 1180] {
            let pad = GridMetrics(windowWidth: width)
            #expect(pad.margin == 32 && pad.columnGap == 16 && pad.helperColumns == 12, "\(width)")
        }
        let tv = GridMetrics(windowWidth: 1920, isTV: true)
        #expect(tv.margin == 80 && tv.verticalMargin == 60 && tv.columnGap == 40 && tv.helperColumns == 12)
        #expect(tv.readableTextWidth == 860 && phone.readableTextWidth == 640)
    }

    @Test("Der Textblock der Apple-TV-Bühne ist 6 von 12 Spalten und 860 pt breit")
    func tvStageTextBlockIsSixColumns() {
        let tv = GridMetrics(windowWidth: 1920, isTV: true)
        #expect(abs(tv.columnSpanWidth(6) - 860) <= Self.tolerance, "\(tv.columnSpanWidth(6))")
    }

    @Test("Hilfsspalten füllen den Inhaltsbereich: alle Spalten ergeben die Inhaltsbreite")
    func helperColumnsFillContentWidth() {
        for width in Self.widths {
            let metrics = Self.metrics(width)
            #expect(abs(metrics.columnSpanWidth(metrics.helperColumns) - metrics.contentWidth) <= Self.tolerance, "\(width)")
        }
    }

    // MARK: - Raster

    @Test("Raster: Karten + Abstände + Ränder ergeben die Fensterbreite, Ränder symmetrisch")
    func gridFillsTheWindow() {
        for width in Self.widths {
            let metrics = Self.metrics(width)
            let columns = CGFloat(metrics.posterGridColumns)
            let card = metrics.gridCardWidth(columns: metrics.posterGridColumns)
            let total = 2 * metrics.margin + columns * card + (columns - 1) * metrics.columnGap
            #expect(abs(total - width) <= Self.tolerance, "\(width): \(total)")
            // Rechter Rand = linker Rand: Karte n endet genau `margin` vor der Fensterkante.
            let lastCardEnd = metrics.margin + columns * card + (columns - 1) * metrics.columnGap
            #expect(abs((width - lastCardEnd) - metrics.margin) <= Self.tolerance, "\(width)")
        }
    }

    @Test("Kartenbreiten sind ungerundet: sie treffen die Formel exakt, nicht ganze Punkte")
    func widthsAreUnrounded() {
        // 393 pt: (393 − 40 − 24) ÷ 3 = 109,666…; gerundet gingen 391 statt 393 auf.
        let phone = GridMetrics(windowWidth: 393)
        #expect(abs(phone.gridCardWidth(columns: 3) - 329.0 / 3) <= 1e-9)
        #expect(phone.gridCardWidth(columns: 3).rounded() * 3 + 2 * 12 + 2 * 20 != 393)
    }

    // MARK: - Reihen

    @Test("Reihen zeigen genau n ganze Karten und eine halbe, erste Karte am Rand")
    func railsShowNPlusHalf() {
        for width in Self.widths {
            let metrics = Self.metrics(width)
            let rails: [(Int, CGFloat)] = [
                (metrics.posterRailWholeCards, metrics.railCardWidth(wholeCards: metrics.posterRailWholeCards)),
                (metrics.landscapeRailWholeCards, metrics.railCardWidth(wholeCards: metrics.landscapeRailWholeCards))
            ]
            for (whole, card) in rails {
                let count = CGFloat(whole)
                // Die erste Karte beginnt an der Randlinie; n ganze Karten samt Abständen folgen.
                let wholeEnd = metrics.margin + count * card + (count - 1) * metrics.columnGap
                // Die nächste Karte beginnt einen Abstand dahinter und ist bis zur Fensterkante sichtbar.
                let visibleOfNext = width - (wholeEnd + metrics.columnGap)
                #expect(abs(visibleOfNext - card / 2) <= Self.tolerance, "\(width): \(whole)½ → sichtbar \(visibleOfNext) von \(card)")
                #expect(card > 0)
            }
        }
    }

    @Test("Karten je Breite: Plakat-Reihe 2½ · 3½ · 4½ · 6½ · 7½, Querkarten 1½ · 2½ · 2½ · 3½ · 3½")
    func railCardCountsPerClass() {
        let posterRows: [(GridMetrics.WidthClass, Int)] = [(.s, 2), (.m, 3), (.l, 4), (.xl, 6), (.tv, 7)]
        let landscapeRows: [(GridMetrics.WidthClass, Int)] = [(.s, 1), (.m, 2), (.l, 2), (.xl, 3), (.tv, 3)]
        let probes: [GridMetrics.WidthClass: GridMetrics] = [
            .s: GridMetrics(windowWidth: 393), .m: GridMetrics(windowWidth: 626), .l: GridMetrics(windowWidth: 820),
            .xl: GridMetrics(windowWidth: 1180), .tv: GridMetrics(windowWidth: 1920, isTV: true)
        ]
        for (widthClass, count) in posterRows { #expect(probes[widthClass]?.posterRailWholeCards == count, "\(widthClass)") }
        for (widthClass, count) in landscapeRows { #expect(probes[widthClass]?.landscapeRailWholeCards == count, "\(widthClass)") }
    }

    // MARK: - Verhältnisse

    @Test("Seitenverhältnisse: Plakat 2:3, Querkarte 16:9, Logofeld 3:2, Kreis 1:1")
    func aspectRatios() {
        for width in Self.widths {
            let metrics = Self.metrics(width)
            let poster = metrics.posterGridCardSize
            #expect(abs(poster.width / poster.height - 2.0 / 3.0) <= 1e-9, "\(width)")
            let rail = metrics.posterRailCardSize
            #expect(abs(rail.width / rail.height - 2.0 / 3.0) <= 1e-9, "\(width)")
            let landscape = metrics.landscapeRailCardSize
            #expect(abs(landscape.width / landscape.height - 16.0 / 9.0) <= 1e-9, "\(width)")
        }
        #expect(GridMetrics.height(forWidth: 96, kind: .logo) == 64)
        #expect(GridMetrics.height(forWidth: 56, kind: .circle) == 56)
        #expect(GridMetrics.CardKind.allCases.count == 4)
    }

    @Test("Beispiele aus 4.3: iPhone 393, iPad 820 und 1180, Apple TV 1920 (Anzeigewerte ±1,5)")
    func examplesFromThePlan() {
        struct Example {
            let width: CGFloat
            let isTV: Bool
            /// Plakat-Reihe, Querkarte, Plakat-Raster als Breite × Höhe.
            let sizes: [CGSize]
        }
        let examples = [
            Example(width: 393, isTV: false, sizes: [Self.size(139, 209), Self.size(240, 135), Self.size(109, 164)]),
            Example(width: 820, isTV: false, sizes: [Self.size(160, 240), Self.size(302, 170), Self.size(112, 168)]),
            Example(width: 1180, isTV: false, sizes: [Self.size(161, 242), Self.size(314, 177), Self.size(172, 258)]),
            Example(width: 1920, isTV: true, sizes: [Self.size(208, 312), Self.size(491, 276), Self.size(217, 326)])
        ]
        for example in examples {
            let metrics = GridMetrics(windowWidth: example.width, isTV: example.isTV)
            let actual = [metrics.posterRailCardSize, metrics.landscapeRailCardSize, metrics.posterGridCardSize]
            for (size, planned) in zip(actual, example.sizes) {
                #expect(abs(size.width - planned.width) <= 1.5, "\(example.width): Breite \(size.width) statt \(planned.width)")
                #expect(abs(size.height - planned.height) <= 1.5, "\(example.width): Höhe \(size.height) statt \(planned.height)")
            }
        }
    }

    private static func size(_ width: CGFloat, _ height: CGFloat) -> CGSize {
        CGSize(width: width, height: height)
    }

    // MARK: - Pixelrundung

    @Test("Nach der Pixelrundung höchstens ein Pixel Abweichung — Breite und Kantenlage")
    func pixelRoundingStaysWithinOnePixel() {
        for width in Self.widths {
            let metrics = Self.metrics(width)
            for scale: CGFloat in [1, 2, 3] {
                let pixel = 1 / scale
                let card = metrics.railCardWidth(wholeCards: metrics.posterRailWholeCards)
                #expect(abs(GridMetrics.pixelRounded(card, scale: scale) - card) <= pixel, "\(width)@\(scale)x")
                for index in 0...metrics.posterRailWholeCards {
                    let edge = metrics.margin + CGFloat(index) * (card + metrics.columnGap)
                    #expect(abs(GridMetrics.pixelRounded(edge, scale: scale) - edge) <= pixel, "\(width)@\(scale)x Kante \(index)")
                }
            }
        }
        // Beispiel: 109,666 pt auf einem 3x-Bildschirm liegt auf dem nächsten Drittelpunkt.
        #expect(abs(GridMetrics.pixelRounded(109.666, scale: 3) - 329.0 / 3) < 1e-9)
    }

    // MARK: - Rollenabstände (4.4) und Skalen

    @Test("Rollenabstände aus 4.4: ein Wert je Rolle und Klasse, alle auf der Skala")
    func roleSpacings() {
        let phone = GridMetrics(windowWidth: 393)
        let pad = GridMetrics(windowWidth: 820)
        let tv = GridMetrics(windowWidth: 1920, isTV: true)

        #expect(phone.rowTitleToCards == 12 && pad.rowTitleToCards == 12 && tv.rowTitleToCards == 24)
        #expect(phone.cardToCardText == 8 && tv.cardToCardText == 16)
        #expect(phone.rowToNextRowTitle == 32 && pad.rowToNextRowTitle == 40 && tv.rowToNextRowTitle == 64)
        #expect(phone.stageToFirstSection == 32 && pad.stageToFirstSection == 40 && tv.stageToFirstSection == 64)
        #expect(phone.textLines == 8 && tv.textLines == 16)
        #expect(phone.headerBlocks == 12 && tv.headerBlocks == 24)
        #expect(phone.buttonGap == 12 && tv.buttonGap == 24)
        #expect(phone.logoToText == 16 && tv.logoToText == 32)
        #expect(phone.rowInnerVertical == 12 && tv.rowInnerVertical == 16)
        #expect(phone.chip == GridMetrics.Chip(height: 32, inset: 12, gap: 8))
        #expect(pad.chip == GridMetrics.Chip(height: 32, inset: 12, gap: 8))
        #expect(tv.chip == GridMetrics.Chip(height: 56, inset: 24, gap: 16))

        for metrics in [phone, pad, tv] {
            let spacings = [
                metrics.margin, metrics.columnGap, metrics.rowTitleToCards, metrics.cardToCardText,
                metrics.rowToNextRowTitle, metrics.stageToFirstSection, metrics.textLines, metrics.headerBlocks,
                metrics.buttonGap, metrics.logoToText, metrics.rowInnerVertical, metrics.chip.inset, metrics.chip.gap
            ]
            for value in spacings { #expect(Spacing.isOnScale(value), "\(metrics.widthClass): \(value)") }
        }
    }

    @Test("Spacing: Skala ist 4 · 8 · 12 · 16 · 20 · 24 · 32 · 40 · 48 · 64 · 80 · 96, Apple TV ab 8")
    func spacingScale() {
        #expect(Spacing.scale == [4, 8, 12, 16, 20, 24, 32, 40, 48, 64, 80, 96])
        #expect(Spacing.tvScale.first == 8)
        #expect(Spacing.scale.allSatisfy { $0.truncatingRemainder(dividingBy: 4) == 0 })
        #expect(!Spacing.isOnScale(10))
    }

    @Test("Der Apple-TV-Satz der Rollenabstände nutzt nur Werte ab 8")
    func tvSpacingsStartAtEight() {
        let tv = GridMetrics(windowWidth: 1920, isTV: true)
        let spacings = [
            tv.margin, tv.columnGap, tv.rowTitleToCards, tv.cardToCardText, tv.rowToNextRowTitle,
            tv.textLines, tv.headerBlocks, tv.logoToText, tv.rowInnerVertical, tv.chip.inset, tv.chip.gap
        ]
        for value in spacings { #expect(Spacing.tvScale.contains(value), "\(value)") }
    }

    @Test("Eckenradien (4.6): klein 4/8, mittel 8/16, Karte 12/16, Fläche 16/24")
    func radii() {
        #expect(Radius.touch.all == [4, 8, 12, 16])
        #expect(Radius.tv.all == [8, 16, 16, 24])
    }

    @Test("Feste Größen (4.5) sind Vielfache von 4 und tragen die Werte der Tabelle")
    func controlMetrics() {
        #expect(ControlMetrics.phone.buttonHeight == 48 && ControlMetrics.pad.buttonHeight == 56 && ControlMetrics.tv.buttonHeight == 64)
        #expect(ControlMetrics.phone.logoField == CGSize(width: 72, height: 48))
        #expect(ControlMetrics.pad.logoField == CGSize(width: 96, height: 64))
        #expect(ControlMetrics.tv.logoField == CGSize(width: 144, height: 96))
        #expect(ControlMetrics.phone.castCircle == 56 && ControlMetrics.pad.castCircle == 64 && ControlMetrics.tv.castCircle == 120)
        #expect(ControlMetrics.phone.channelRowMinHeight == 72 && ControlMetrics.pad.channelRowMinHeight == 88 && ControlMetrics.tv.channelRowMinHeight == 128)
        #expect(ControlMetrics.phone.playerSecondary == 56 && ControlMetrics.phone.playerPrimary == 80)
        for metrics in [ControlMetrics.phone, .pad, .tv] {
            for value in metrics.multiplesOfFour { #expect(value.truncatingRemainder(dividingBy: 4) == 0, "\(value)") }
        }
        // Logofeld bleibt 3:2.
        for metrics in [ControlMetrics.phone, .pad, .tv] {
            #expect(metrics.logoField.width / metrics.logoField.height == 1.5)
        }
    }

    @Test("Fensterbreite einer Listenseite: gemessen gewinnt, davor trägt nur die Größenklasse als Anfangswert (R7b)")
    func resolvedWindowWidth() {
        #expect(GridMetrics.resolvedWindowWidth(measured: 626, isRegularSizeClass: false) == 626)
        #expect(GridMetrics.resolvedWindowWidth(measured: 393, isRegularSizeClass: true) == 393)
        #expect(GridMetrics.resolvedWindowWidth(measured: 0, isRegularSizeClass: true) == GridMetrics.mediumThreshold)
        #expect(GridMetrics.resolvedWindowWidth(measured: 0, isRegularSizeClass: false) == 0)
        // Der Anfangswert ergibt Rand 32 bzw. 20 wie die Größenklasse heute.
        #expect(GridMetrics(windowWidth: GridMetrics.resolvedWindowWidth(measured: 0, isRegularSizeClass: true)).margin == 32)
        #expect(GridMetrics(windowWidth: GridMetrics.resolvedWindowWidth(measured: 0, isRegularSizeClass: false)).margin == 20)
    }

    @Test("Mindesthöhe der Listenzeilen: 56, Vielfaches von 4, gleich für alle Größenklassen (R7b)")
    func listRowMinHeight() {
        #expect(ControlMetrics.listRowMinHeight == 56)
        #expect(ControlMetrics.listRowMinHeight.truncatingRemainder(dividingBy: 4) == 0)
    }
}
