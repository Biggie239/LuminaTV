import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// B-898 R10a-4: Maßquelle der Zustandsflächen (PIN-Blatt, Sperrseiten). Hält fest, dass kein Maß von der Skala
/// abweicht und dass die Werte die bisherigen der Ansichten sind (der PR ändert nur Ort und Namen, keine Zahlen).
@Suite struct StatePanelMetricsTests {
    @Test func everySpacingIsOnTheScale() {
        for value in StatePanelMetrics.spacings {
            #expect(Spacing.isOnScale(value), "\(value) liegt nicht auf der Abstandsskala")
        }
    }

    @Test func theValuesAreTheFormerOnesOfTheViews() {
        #expect(StatePanelMetrics.readingWidth == 420)
        #expect(StatePanelMetrics.stackSpacing == 16)
        #expect(StatePanelMetrics.sectionSpacing == 24)
        #expect(StatePanelMetrics.titleToHint == 8)
        #expect(StatePanelMetrics.entrySpacing == 20)
        #expect(StatePanelMetrics.actionSpacing == 8)
        #expect(StatePanelMetrics.tightSpacing == 4)
        #expect(StatePanelMetrics.pageInset == 24)
        #expect(StatePanelMetrics.sheetInset == 20)
        #expect(StatePanelMetrics.barInset == 8)
        #expect(StatePanelMetrics.fieldVerticalInset == 12)
        #expect(StatePanelMetrics.fieldHorizontalInset == 16)
        #expect(StatePanelMetrics.pinDotSide == 16)
        #expect(StatePanelMetrics.pinDotStroke == 2)
        #expect(StatePanelMetrics.minimumTargetHeight == 44)
    }

    /// Das PIN-Feld liegt auf der Karte-Stufe der Radienskala (12), nicht auf einem freien Wert.
    @Test func theFieldRadiusIsTheCardRadius() {
        #expect(StatePanelMetrics.fieldRadius == Radius.touch.card)
        #expect(Radius.touch.all.contains(StatePanelMetrics.fieldRadius))
    }

    /// Die Lesebreite ist die einzige Zahl außerhalb der Skala (benannte Ausnahme) und liegt über der Mindest-Bedienfläche.
    @Test func theReadingWidthIsWiderThanTheTouchTarget() {
        #expect(StatePanelMetrics.readingWidth > StatePanelMetrics.minimumTargetHeight)
    }

    // MARK: - Apple TV (R10b-3b)

    /// Die tvOS-Abstände liegen auf der Abstandsskala; Ränder und Breite stammen aus `GridMetrics` des Apple TV.
    @Test func theTVValuesComeFromTheScaleAndTheGrid() {
        for value in StatePanelMetrics.AppleTV.spacings {
            #expect(Spacing.isOnScale(value), "\(value) liegt nicht auf der Abstandsskala")
        }
        let grid = GridMetrics(windowWidth: 0, isTV: true)
        #expect(StatePanelMetrics.AppleTV.gridColumnInset == grid.margin)
        #expect(StatePanelMetrics.AppleTV.gridVerticalInset == grid.verticalMargin)
        #expect(StatePanelMetrics.AppleTV.columnWidth == grid.readableTextWidth)
        #expect(StatePanelMetrics.AppleTV.unboundedColumnWidth == .infinity)
    }

    /// Die tvOS-Werte sind die bisherigen der vier Ansichten (nur Ort und Name ändern sich).
    @Test func theTVValuesAreTheFormerOnesOfTheViews() {
        #expect(StatePanelMetrics.AppleTV.stackSpacing == 24)
        #expect(StatePanelMetrics.AppleTV.progressColumnSpacing == 32)
        #expect(StatePanelMetrics.AppleTV.progressSpacing == 32)
        #expect(StatePanelMetrics.AppleTV.textSpacing == 16)
        #expect(StatePanelMetrics.AppleTV.actionSpacing == 16)
        #expect(StatePanelMetrics.AppleTV.sourceSwitchColumnSpacing == 24)
        #expect(StatePanelMetrics.AppleTV.narrowColumnInset == 32)
        #expect(StatePanelMetrics.AppleTV.gridColumnInset == 80)
        #expect(StatePanelMetrics.AppleTV.gridVerticalInset == 60)
        #expect(StatePanelMetrics.AppleTV.columnWidth == 860)
    }

    // MARK: - Jugendschutz Apple TV (R10b-4)

    /// Die Maße des PIN-Felds und der Sperrseiten sind die bisherigen Zahlen der Ansichten.
    @Test func theParentalTVValuesAreTheFormerOnesOfTheViews() {
        #expect(StatePanelMetrics.AppleTV.pinKeyWidth == 170)
        #expect(StatePanelMetrics.AppleTV.pinKeyHeight == 108)
        #expect(StatePanelMetrics.AppleTV.pinDotSide == 30)
        #expect(StatePanelMetrics.AppleTV.pinDotStroke == 3)
        #expect(StatePanelMetrics.AppleTV.pinColumnMaxWidth == 1100)
        #expect(StatePanelMetrics.AppleTV.pinStatusMinHeight == 84)
        #expect(StatePanelMetrics.AppleTV.gateActionsMaxWidth == 720)
        #expect(StatePanelMetrics.AppleTV.gateHorizontalInset == 160)
    }

    /// Diese acht Werte sind benannte Ausnahmen (`raster-ausnahme`): keiner liegt auf der Skala, keiner steht in
    /// `AppleTV.spacings`. Dort stehen nur Skalenwerte.
    @Test func theParentalTVExceptionsStayOutOfTheScaleList() {
        let exceptions: [CGFloat] = [
            StatePanelMetrics.AppleTV.pinKeyWidth, StatePanelMetrics.AppleTV.pinKeyHeight,
            StatePanelMetrics.AppleTV.pinDotSide, StatePanelMetrics.AppleTV.pinDotStroke,
            StatePanelMetrics.AppleTV.pinColumnMaxWidth, StatePanelMetrics.AppleTV.pinStatusMinHeight,
            StatePanelMetrics.AppleTV.gateActionsMaxWidth, StatePanelMetrics.AppleTV.gateHorizontalInset
        ]
        for value in exceptions {
            #expect(!Spacing.isOnScale(value), "\(value) liegt auf der Skala und ist keine Ausnahme")
            #expect(!StatePanelMetrics.AppleTV.spacings.contains(value))
        }
    }

    /// Die Weiche liefert auf iPhone und iPad den Touch-Wert (die Paket-Tests laufen auf einem iPhone-Simulator).
    @Test func theResolverPicksThePlatformValue() {
        #if os(tvOS)
        #expect(StatePanelMetrics.resolved(tv: 1, touch: 2) == 1)
        #else
        #expect(StatePanelMetrics.resolved(tv: 1, touch: 2) == 2)
        #endif
    }
}
