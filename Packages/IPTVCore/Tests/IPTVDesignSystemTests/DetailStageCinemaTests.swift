import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// **Kinobühne der Detailseite** (Nutzerentscheide 2026-12-22): Szenenbild und Plakat haben in jedem Fenster dieselbe Höhe,
/// Infoblock und „Abspielen“ stehen an derselben Stelle, und beides ist die Rechnung der Start-Bühne.
@Suite("DetailStageMetrics — Kinobühne: beide Darstellungen gleich")
struct DetailStageCinemaTests {
    struct Window: Sendable, CustomStringConvertible {
        let width: CGFloat, height: CGFloat, top: CGFloat, bottom: CGFloat
        var description: String { "\(width) × \(height)" }
    }

    /// iPhone klein und groß, Duo aufgeklappt, iPad mini, iPad hoch, iPad quer, iPhone quer.
    static let windows: [Window] = [
        Window(width: 375, height: 667, top: 64, bottom: 0), Window(width: 402, height: 791, top: 116, bottom: 83),
        Window(width: 780, height: 1_000, top: 80, bottom: 25), Window(width: 744, height: 1_108, top: 82, bottom: 25),
        Window(width: 834, height: 1_185, top: 82, bottom: 25), Window(width: 1_194, height: 809, top: 82, bottom: 25),
        Window(width: 750, height: 381, top: 54, bottom: 21)
    ]
    static let sizes: [DynamicTypeSize] = [.xSmall, .large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5]

    private func metrics(
        _ arrangement: DetailStageMetrics.Arrangement, _ window: Window, _ size: DynamicTypeSize = .large,
        meta: Bool = true, ratings: Bool = true
    ) -> DetailStageMetrics {
        DetailStageMetrics(
            arrangement: arrangement, windowWidth: window.width, visibleHeight: window.height, topInset: window.top,
            bottomInset: window.bottom, dynamicTypeSize: size, reservesMetaRow: meta, reservesRatingRow: ratings
        )
    }

    @Test(arguments: windows, sizes)
    func sceneAndPosterShareTheHeightTheTextAndTheButton(window: Window, size: DynamicTypeSize) {
        let scene = metrics(.scene, window, size), poster = metrics(.split, window, size)
        #expect(scene.headHeight == poster.headHeight)
        #expect(scene.infoTop == poster.infoTop && scene.actionRowBottom == poster.actionRowBottom)
        #expect(scene.textBlockWidth == poster.textBlockWidth && scene.actionRowWidth == poster.actionRowWidth)
        #expect(scene.titleLineLimit == poster.titleLineLimit)
    }

    @Test(arguments: windows, sizes)
    func theHeadIsTheStartStageOfTheSameWindow(window: Window, size: DynamicTypeSize) {
        let head = metrics(.scene, window, size)
        let home = HomeStageMetrics(
            arrangement: .scene, windowWidth: window.width, visibleHeight: window.height, topInset: window.top,
            bottomInset: window.bottom, dynamicTypeSize: size
        )
        #expect(head.headHeight == home.stageHeight)
        #expect(head.actionRowBottom == home.stageHeight - home.footInset)
    }

    /// Weder Angaben noch Wertungen noch ihre Reservierung ändern Höhe, Knopf, Titelzeilen oder die Messung des Schattens.
    @Test(arguments: windows, sizes)
    func missingRowsMoveNothing(window: Window, size: DynamicTypeSize) {
        for arrangement in [DetailStageMetrics.Arrangement.scene, .split] {
            let full = metrics(arrangement, window, size)
            let bare = metrics(arrangement, window, size, meta: false, ratings: false)
            #expect(full.headHeight == bare.headHeight && full.actionRowBottom == bare.actionRowBottom)
            #expect(full.titleLineLimit == bare.titleLineLimit && full.sceneScrim(onPoster: false) == bare.sceneScrim(onPoster: false))
        }
    }

    @Test(arguments: windows, sizes)
    func theInfoBlockStaysBelowTheToolbar(window: Window, size: DynamicTypeSize) {
        let head = metrics(.scene, window, size)
        #expect(head.infoTop >= window.top + DetailStageMetrics.topBand - 0.001, "Oberkante \(head.infoTop)")
    }

    /// Bis zur größten normalen Schrift ist „Abspielen“ auf iPhone und iPad ohne Scrollen zu sehen — auch beim Plakat.
    /// Ausgenommen das iPhone quer (letztes Fenster): Leiste und Infoblock sind dort zusammen höher als das Fenster.
    @Test(arguments: windows.dropLast(), [DynamicTypeSize.xSmall, .large, .xxxLarge])
    func playIsVisibleWithoutScrolling(window: Window, size: DynamicTypeSize) {
        #expect(metrics(.split, window, size).actionRowBottom <= window.height)
    }

    @Test func thePosterStacksInNarrowWindowsAndAtAccessibilitySizesUnlessTheStageFillsTheWindow() {
        let phone = Self.windows[1], tall = Self.windows[4], wide = Self.windows[5]
        #expect(metrics(.split, phone).arrangement == .poster)
        #expect(metrics(.split, tall).arrangement == .split)
        #expect(metrics(.split, tall, .accessibility1).arrangement == .poster)
        #expect(metrics(.scene, tall, .accessibility1).textBlockWidth == metrics(.scene, tall).grid.contentWidth, "gestapelt braucht der Text die Breite")
        #expect(metrics(.split, wide).stage.fillsWindow && metrics(.split, wide).arrangement == .split)
        #expect(metrics(.scene, phone).arrangement == .scene && metrics(.scene, tall, .accessibility5).arrangement == .scene)
        #expect(DetailStageMetrics.arrangement(for: .poster) == .split && DetailStageMetrics.arrangement(for: .backdrop) == .scene)
    }

    @Test(arguments: windows, sizes)
    func theSidePosterStandsOnTheRightMarginLevelWithTheButtonAndClearOfTheText(window: Window, size: DynamicTypeSize) {
        let head = metrics(.split, window, size)
        guard head.arrangement == .split else { return }
        let poster = head.sidePosterSize
        #expect(abs(poster.height - poster.width * 1.5) < 0.001, "unbeschnitten")
        #expect(abs(head.sidePosterTop + poster.height - head.actionRowBottom) < 0.001)
        #expect(abs(head.sidePosterLeading + poster.width - (window.width - head.grid.margin)) < 0.001)
        #expect(head.sidePosterTop >= window.top + DetailStageMetrics.topBand - 0.001)
        #expect(head.sidePosterLeading >= head.contentLeading + head.textBlockWidth, "Text und Plakat überdecken sich")
    }

    @Test func theStackedPosterIsUncroppedAndFittedOnlyWhenTheHeadIsShorter() {
        let tall = metrics(.split, Window(width: 402, height: 791, top: 116, bottom: 83))
        #expect(tall.stackedPosterHeight == 603)
        let short = metrics(.split, Window(width: 375, height: 560, top: 64, bottom: 0))
        #expect(short.stackedPosterHeight == short.headHeight && short.headHeight < short.drawnWidth * 1.5)
    }

    // MARK: - Drei Titelzeilen bei großer Schrift

    @Test(arguments: windows, sizes)
    func aThirdTitleLineOnlyAtAccessibilitySizesAndOnlyWhereItFits(window: Window, size: DynamicTypeSize) {
        let head = metrics(.scene, window, size)
        let need = window.top + DetailStageMetrics.topBand + head.stage.infoBlockHeight + StageTextMetrics.titleLineHeight(size)
            + head.stage.footInset
        #expect(head.titleLineLimit == (size.isAccessibilitySize && need <= head.headHeight ? 3 : 2))
    }

    @Test func thePhoneShowsThreeTitleLinesAtAX2() {
        #expect(metrics(.split, Self.windows[1], .accessibility2).titleLineLimit == 3)
    }

    // MARK: - Lesbarkeit

    /// Heller Text auf einem rein weißen Bild hält hinter dem ganzen Infoblock mehr als 4,5 : 1.
    @Test(arguments: windows, [false, true])
    func theTextIsReadableOnAWhiteImage(window: Window, increased: Bool) {
        let head = metrics(.scene, window)
        for onPoster in [false, true] where !onPoster || head.isStacked {
            let scrim = head.sceneScrim(onPoster: onPoster)
            let coverage = StageSceneScrim.coverage(for: [[1, 1, 1]], increasedContrast: increased)
            let fade = scrim.fade(coverage: coverage)
            for y in stride(from: scrim.textFrame.minY, through: min(scrim.textFrame.maxY, scrim.area.height), by: 4) {
                let drawn = fade.coverage(at: y / scrim.area.height)
                #expect(StageSceneScrim.contrast(onPixel: [1, 1, 1], coverage: drawn) >= 4.5, "\(onPoster) y \(y)")
            }
        }
    }

    @Test func withoutAnImageTheFadeCoversTheWholeInfoBlock() {
        let head = metrics(.scene, Self.windows[1])
        #expect(head.emptyFade(increasedContrast: false).coverage(at: head.infoTop / head.headHeight) >= 0.76 - 1e-9)
        #expect(head.sideCover(increasedContrast: true) >= head.sideCover(increasedContrast: false))
    }
}
