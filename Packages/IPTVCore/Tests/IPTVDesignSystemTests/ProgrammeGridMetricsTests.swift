import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Rechentest der Raster-Maße (B-898 R8b-1, Plan 7.1) und der Zellen-Kontraste (Plan 7.2).
@Suite("Programm-Raster — Maße und Kontrast (7.1, 7.2)")
struct ProgrammeGridMetricsTests {
    @Test func tableMatchesPlan() {
        let small = ProgrammeGridMetrics(fieldClass: .small)
        let regular = ProgrammeGridMetrics(fieldClass: .regular)
        let tv = ProgrammeGridMetrics(fieldClass: .tv)
        #expect([small.columnWidth, regular.columnWidth, tv.columnWidth] == [84, 120, 300])
        #expect([small.laneHeight, regular.laneHeight, tv.laneHeight] == [72, 80, 116])
        #expect([small.headerHeight, regular.headerHeight, tv.headerHeight] == [28, 28, 52])
        #expect(small.logoField == CGSize(width: 60, height: 40))
        #expect(regular.logoField == CGSize(width: 72, height: 48))
        #expect(tv.logoField == CGSize(width: 96, height: 64))
        #expect([small.cellRadius, regular.cellRadius, tv.cellRadius] == [8, 8, 16])
        #expect([small.barHeight, regular.barHeight, tv.barHeight] == [4, 4, 8])
        // Haftreserve: Restzeit-Stufe bei Standardschrift bzw. Titelreserve ohne Restzeit.
        #expect([small, regular, tv].map { $0.stickyLabelReserve(level: .remaining) } == [104, 104, 216])
        #expect([small, regular, tv].map { $0.stickyLabelReserve(level: nil) } == [104, 104, 320])
    }

    /// Die Klasse folgt der verfügbaren Rasterbreite und der Schwelle 700 (F4): 699 schmal, 700 breit.
    @Test func theClassFollowsTheGridWidthAndTheThreshold() {
        #expect(ProgrammeGridMetrics(gridWidth: 699).fieldClass == .small)
        #expect(ProgrammeGridMetrics(gridWidth: 700).fieldClass == .regular)
        #expect(ProgrammeGridMetrics(gridWidth: 393).fieldClass == .small)
        #expect(ProgrammeGridMetrics(gridWidth: 1180).fieldClass == .regular)
        #expect(ProgrammeGridMetrics(gridWidth: 300, isTV: true).fieldClass == .tv)
    }

    /// Alle Zahlen liegen auf der Abstandsskala, sind Vielfache von 4 oder eine benannte Haarlinie.
    @Test(arguments: [LogoFieldClass.small, .regular, .tv])
    func everyValueIsOnTheScaleOrANamedHairline(fieldClass: LogoFieldClass) {
        let metrics = ProgrammeGridMetrics(fieldClass: fieldClass)
        let values = [
            metrics.columnWidth, metrics.laneHeight, metrics.headerHeight, metrics.logoField.width,
            metrics.logoField.height, metrics.cellRadius, metrics.barHeight, metrics.cellInsetVertical,
            metrics.labelInsetHorizontal, metrics.labelInsetVertical, metrics.labelLineSpacing, metrics.barInset,
            metrics.nowDotSize, metrics.channelNameInset, metrics.cellInsetHorizontal,
            metrics.stickyLabelReserve(level: nil), metrics.stickyLabelReserve(level: .remaining)
        ]
        let hairlines: [CGFloat] = [Spacing.hairline, Spacing.hairlineTV]
        for value in values {
            #expect(value.truncatingRemainder(dividingBy: 4) == 0 || hairlines.contains(value), "\(value)")
        }
    }

    /// Radius und Balken sind dieselben Werte wie auf Karten und Senderzeile (eine Quelle).
    @Test func radiusAndBarShareTheirSourceWithTheRest() {
        for fieldClass in [LogoFieldClass.small, .regular, .tv] {
            let grid = ProgrammeGridMetrics(fieldClass: fieldClass)
            #expect(grid.barHeight == ChannelRowMetrics(fieldClass: fieldClass).barHeight)
            #expect(grid.nowDotSize == ChannelRowMetrics(fieldClass: fieldClass).liveDotSize)
            #expect(grid.cellRadius == (fieldClass == .tv ? Radius.tv : Radius.touch).medium)
        }
    }

    /// Das Logofeld samt Namensrand passt in die Senderspalte, auch ab Bedienungshilfe-Größen (F4, 699/700 pt).
    @Test(arguments: [699, 700] as [CGFloat], [false, true])
    func theLogoFitsTheColumnAtTheThreshold(width: CGFloat, accessibility: Bool) {
        let metrics = ProgrammeGridMetrics(gridWidth: width)
        let column = metrics.columnWidth(isAccessibilitySize: accessibility)
        #expect(metrics.logoField.width + 2 * metrics.channelNameInset <= column)
        #expect(metrics.logoField.height < metrics.laneHeight)
    }

    @Test func scalingFollowsTheTextWithinTheCaps() {
        let small = ProgrammeGridMetrics(fieldClass: .small)
        let regular = ProgrammeGridMetrics(fieldClass: .regular)
        #expect(small.laneHeight(textScale: 1, isAccessibilitySize: false) == 72)
        #expect(regular.laneHeight(textScale: 1, isAccessibilitySize: false) == 80)
        // Deckel im Normalbereich 1,6; ab Bedienungshilfe-Größen 3,2.
        #expect(small.laneHeight(textScale: 2, isAccessibilitySize: false) == 115)
        #expect(small.laneHeight(textScale: 5, isAccessibilitySize: true) == 230)
        #expect(small.laneHeight(textScale: 0.5, isAccessibilitySize: false) == 72)
        // Zeitleiste wächst höchstens auf das Doppelte.
        #expect(small.headerHeight(textScale: 1, isAccessibilitySize: false) == 28)
        #expect(small.headerHeight(textScale: 1.5, isAccessibilitySize: false) == 42)
        #expect(small.headerHeight(textScale: 5, isAccessibilitySize: true) == 56)
        // Senderspalte: ein Viertel mehr ab Bedienungshilfe-Größen.
        #expect(small.columnWidth(isAccessibilitySize: true) == 105)
        #expect(regular.columnWidth(isAccessibilitySize: true) == 150)
        #expect(small.columnWidth(isAccessibilitySize: false) == 84)
    }

    @Test func theAppleTVDoesNotScale() {
        let tv = ProgrammeGridMetrics(fieldClass: .tv)
        #expect(tv.laneHeight(textScale: 3, isAccessibilitySize: true) == 116)
        #expect(tv.headerHeight(textScale: 3, isAccessibilitySize: true) == 52)
        #expect(tv.columnWidth(isAccessibilitySize: true) == 300)
    }

    // MARK: - Vorrang der Restzeit in der laufenden Zelle

    /// Die alte Grenze 150 pt ist weg: Unter und über ihr steht die Restzeit; die Zeitspanne erst ab 180 pt.
    @Test func theRemainingTimeStaysOnBothSidesOfTheOldLimit() {
        let metrics = ProgrammeGridMetrics(fieldClass: .small)
        for width in [105, 149, 150, 151, 179] as [CGFloat] {
            #expect(metrics.remainingTimeLevel(cellWidth: width) == .remaining, "Breite \(width)")
        }
        #expect(metrics.remainingTimeLevel(cellWidth: 180) == .remainingAndRange)
        #expect(metrics.remainingTimeLevel(cellWidth: 400) == .remainingAndRange)
    }

    /// Bei Platzmangel entfällt zuerst die Zeitspanne, dann „noch“, zuletzt die Zeile — nie die Restzeit vor der Zeitspanne.
    @Test(arguments: [LogoFieldClass.small, .regular, .tv])
    func spaceRunningOutDropsTheRangeFirstThenTheWordThenTheLine(fieldClass: LogoFieldClass) {
        let metrics = ProgrammeGridMetrics(fieldClass: fieldClass)
        var previous = ProgrammeGridMetrics.RemainingTimeLevel.none
        var seen: Set<ProgrammeGridMetrics.RemainingTimeLevel> = []
        for width in stride(from: 0, through: 600, by: 1) {
            let level = metrics.remainingTimeLevel(cellWidth: CGFloat(width))
            #expect(level >= previous, "Stufe fällt bei wachsender Breite \(width)")
            previous = level
            seen.insert(level)
        }
        #expect(seen.count == 4)
    }

    /// Schmale Grenzfälle auf iPhone und iPad: 30 pt nichts, 72 pt Kurzform, 104 pt „noch 5 Min.“.
    @Test func theNarrowestCellsFallBackStepByStep() {
        let metrics = ProgrammeGridMetrics(fieldClass: .small)
        #expect(metrics.remainingTimeLevel(cellWidth: 30) == .none)
        #expect(metrics.remainingTimeLevel(cellWidth: 71) == .none)
        #expect(metrics.remainingTimeLevel(cellWidth: 72) == .shortRemaining)
        #expect(metrics.remainingTimeLevel(cellWidth: 103) == .shortRemaining)
        #expect(metrics.remainingTimeLevel(cellWidth: 104) == .remaining)
    }

    /// **Eine Breitenentscheidung**: Die Haftreserve trägt die Breite der gewählten Stufe bei
    /// der aktuellen Schrift — über alle Schriftfaktoren und Plattformen — und passt in die Zelle.
    @Test(arguments: [LogoFieldClass.small, .regular, .tv])
    func theStickyReserveCarriesTheChosenStageAtEveryFontFactor(fieldClass: LogoFieldClass) {
        let metrics = ProgrammeGridMetrics(fieldClass: fieldClass)
        for scale in [1, 1.25, 1.5, 2, 2.5, 3, 3.2, 3.6] as [CGFloat] {
            for width in stride(from: 0, through: 1_400, by: 1) {
                let cell = CGFloat(width)
                let level = metrics.remainingTimeLevel(cellWidth: cell, textScale: scale)
                let reserve = metrics.stickyLabelReserve(level: level, textScale: scale)
                guard level != .none else { continue }
                #expect(reserve >= metrics.remainingStageWidth(for: level, textScale: scale), "Faktor \(scale), Breite \(width)")
                #expect(reserve <= cell, "Reserve \(reserve) passt nicht in die Zelle \(cell) (Faktor \(scale))")
            }
        }
    }

    /// Die Reserve wächst auf iPhone und iPad mit der Schrift, auf dem Apple TV nicht; der Titel ohne Restzeit behält 320.
    @Test func theReserveGrowsWithTheFontOnPhoneAndPadOnly() {
        let phone = ProgrammeGridMetrics(fieldClass: .small)
        #expect(phone.stickyLabelReserve(level: .remaining, textScale: 3.2) == 104 * 3.2)
        #expect(phone.stickyLabelReserve(level: .shortRemaining, textScale: 3.2) == 72 * 3.2)
        #expect(phone.stickyLabelReserve(level: nil, textScale: 3) == 312)
        let tv = ProgrammeGridMetrics(fieldClass: .tv)
        #expect(tv.stickyLabelReserve(level: .remaining, textScale: 3.2) == 216)
        #expect(tv.stickyLabelReserve(level: nil, textScale: 3.2) == 320)
    }

    /// Die Schwellen wachsen mit der Schrift; auf dem Apple TV nicht.
    @Test func theThresholdsGrowWithTheText() {
        let phone = ProgrammeGridMetrics(fieldClass: .small)
        #expect(phone.remainingTimeLevel(cellWidth: 150, textScale: 1) == .remaining)
        #expect(phone.remainingTimeLevel(cellWidth: 150, textScale: 2) == .shortRemaining)
        #expect(phone.remainingTimeLevel(cellWidth: 150, textScale: 3.2) == .none)
        let tv = ProgrammeGridMetrics(fieldClass: .tv)
        #expect(tv.remainingTimeLevel(cellWidth: 240, textScale: 3.2) == .remaining)
    }

    // MARK: - Kontrast der Zellrollen (7.1, 7.2)

    /// Text primär und sekundär auf allen drei Zellflächen (vergangen: Boden, kommend: Fläche, laufend: Fläche 2),
    /// in beiden Modi: mindestens 4,5:1 (kleine Schrift).
    @Test(arguments: [ColorScheme.light, .dark])
    func cellTextHoldsOnEveryCellGround(scheme: ColorScheme) {
        let grounds = [
            DesignTokens.background(for: scheme), DesignTokens.elevatedBackground(for: scheme),
            DesignTokens.surface2(for: scheme)
        ]
        for ground in grounds {
            #expect(ContrastRGB.contrast(DesignTokens.primaryText(for: scheme), ground) >= 4.5)
            #expect(ContrastRGB.contrast(DesignTokens.secondaryText(for: scheme), ground) >= 4.5)
        }
    }

    /// Restzeit in Text primär (neutral, nicht Amber; Annahme A3) auf der laufenden Zelle (Fläche 2): kleine Schrift,
    /// mindestens 4,5:1 (gerechnet 14,5:1 hell, 10,9:1 dunkel).
    @Test(arguments: [ColorScheme.light, .dark])
    func theRemainingTimeHoldsOnTheRunningCell(scheme: ColorScheme) {
        #expect(ContrastRGB.contrast(DesignTokens.primaryText(for: scheme), DesignTokens.surface2(for: scheme)) >= 4.5)
    }

    /// Zellgrenze (`controlOutline`): Nicht-Text-Kontrast 3:1 gegen Boden und Fläche und Fläche 2.
    @Test(arguments: [ColorScheme.light, .dark])
    func theCellOutlineHoldsOnEveryGround(scheme: ColorScheme) {
        let outline = DesignTokens.controlOutline(for: scheme)
        for ground in [
            DesignTokens.background(for: scheme), DesignTokens.elevatedBackground(for: scheme),
            DesignTokens.surface2(for: scheme)
        ] {
            #expect(ContrastRGB.contrast(outline, ground) >= 3.0)
        }
    }

    /// Jetzt-Linie in `statusRed(for:)` gegen den Boden: mindestens 3:1 (Linie und Punkt), in beiden Modi.
    /// Der feste Dunkel-Wert hatte auf hellem Boden nur rund 3,1:1 (Plan 2.4, Befund 8).
    @Test(arguments: [ColorScheme.light, .dark])
    func theNowLineHoldsOnTheFloor(scheme: ColorScheme) {
        let red = DesignTokens.statusRed(for: scheme)
        #expect(ContrastRGB.contrast(red, DesignTokens.background(for: scheme)) >= 4.5)
        #expect(ContrastRGB.contrast(red, DesignTokens.surface2(for: scheme)) >= 3.0)
    }
}
