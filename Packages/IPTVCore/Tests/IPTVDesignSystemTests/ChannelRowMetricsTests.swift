import Testing
import CoreGraphics
@testable import IPTVDesignSystem

/// Rechentest der Senderzeilen-Maße (B-898 R8a-2, Plan 6.2).
@Suite struct ChannelRowMetricsTests {
    @Test func tableMatchesPlan() {
        let small = ChannelRowMetrics(fieldClass: .small)
        let regular = ChannelRowMetrics(fieldClass: .regular)
        let tv = ChannelRowMetrics(fieldClass: .tv)
        #expect([small.logoToText, regular.logoToText, tv.logoToText] == [16, 16, 32])
        #expect([small.verticalPadding, regular.verticalPadding, tv.verticalPadding] == [12, 12, 16])
        #expect([small.minimumHeight, regular.minimumHeight, tv.minimumHeight] == [72, 88, 128])
        #expect([small.nameToMain, regular.nameToMain, tv.nameToMain] == [4, 4, 8])
        #expect([small.mainToBar, regular.mainToBar, tv.mainToBar] == [8, 8, 8])
        #expect([small.barToNext, regular.barToNext, tv.barToNext] == [8, 8, 8])
        #expect([small.barHeight, regular.barHeight, tv.barHeight] == [4, 4, 8])
        // R8a-3: Spalt zwischen Fokusring und Inhalt nur auf dem Apple TV.
        #expect([small.horizontalPadding, regular.horizontalPadding, tv.horizontalPadding] == [0, 0, 24])
    }

    @Test(arguments: [LogoFieldClass.small, .regular, .tv])
    func everyValueIsOnTheSpacingScaleOrAFourMultiple(fieldClass: LogoFieldClass) {
        let metrics = ChannelRowMetrics(fieldClass: fieldClass)
        let values = [
            metrics.logoToText, metrics.verticalPadding, metrics.minimumHeight, metrics.nameToMain, metrics.mainToBar,
            metrics.barToNext, metrics.barHeight, metrics.horizontalPadding, metrics.liveDotSize, metrics.liveDotToName,
            metrics.nameLineHeight, metrics.mainLineHeight, metrics.nextLineHeight
        ]
        for value in values {
            #expect(value.truncatingRemainder(dividingBy: 4) == 0, "\(value) ist kein Vielfaches von 4")
        }
    }

    /// Mindesthöhe 72/88 ist genau das Logofeld (48/64) plus 2 × 12: das Logofeld bestimmt die kompakte Zeile.
    @Test func minimumHeightIsTheLogoFieldPlusPadding() {
        for (fieldClass, role) in [(LogoFieldClass.small, LogoFieldRole.row), (.regular, .row)] {
            let metrics = ChannelRowMetrics(fieldClass: fieldClass)
            let field = LogoFieldMetrics.field(role: role, class: fieldClass)
            #expect(metrics.minimumHeight == field.height + 2 * metrics.verticalPadding)
        }
    }

    @Test func programmeBlockIsTheSumOfLinesAndGaps() {
        let metrics = ChannelRowMetrics(fieldClass: .small)
        // 16 + 4 + 24 + 8 + 4 + 8 + 16
        #expect(metrics.nominalProgrammeBlockHeight == 80)
        #expect(metrics.nominalProgrammeRowHeight == 104)
        // Zweizeilige Hauptzeile (Bedienungshilfe) verlängert den Block um genau eine Hauptzeile.
        let accessibility = metrics.programmeBlockHeight(nameLine: 16, mainLine: 24, mainLines: 2, nextLine: 16)
        #expect(accessibility == 104)
    }

    /// Apple TV (R8a-3): 32 + 8 + 36 + 8 + 8 + 8 + 32 = 132 Block, plus 2 × 16 = 164; die kompakte Zeile bleibt bei der
    /// Mindesthöhe 128 (Logofeld 96 plus 2 × 16).
    @Test func tvRowHeightsAreFixed() {
        let metrics = ChannelRowMetrics(fieldClass: .tv)
        #expect(metrics.nominalProgrammeBlockHeight == 132)
        #expect(metrics.nominalProgrammeRowHeight == 164)
        let field = LogoFieldMetrics.field(role: .row, class: .tv)
        #expect(metrics.minimumHeight == field.height + 2 * metrics.verticalPadding)
    }

    @Test func compactBlockIsOnlyTheMainLine() {
        let metrics = ChannelRowMetrics(fieldClass: .regular)
        #expect(metrics.compactBlockHeight(mainLine: 24, mainLines: 1) == 24)
        #expect(metrics.compactBlockHeight(mainLine: 24, mainLines: 2) == 48)
        #expect(ChannelRowMetrics.mainLineCount(isAccessibilitySize: false) == 1)
        #expect(ChannelRowMetrics.mainLineCount(isAccessibilitySize: true) == 2)
    }

    @Test func separatorStartsWhereTheTextStarts() {
        let metrics = ChannelRowMetrics(fieldClass: .regular)
        #expect(metrics.separatorLeadingInset(logoWidth: 96) == 112)
    }

    @Test func programmeBlockIsAlwaysTallerThanCompact() {
        for fieldClass in [LogoFieldClass.small, .regular, .tv] {
            let metrics = ChannelRowMetrics(fieldClass: fieldClass)
            #expect(metrics.nominalProgrammeBlockHeight > metrics.compactBlockHeight(mainLine: metrics.mainLineHeight, mainLines: 1))
        }
    }
}
