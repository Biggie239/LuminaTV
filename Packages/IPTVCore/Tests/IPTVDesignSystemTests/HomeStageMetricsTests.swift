import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Reine Rechnungen der Start-Bühne auf iPhone und iPad (B-898 R3, Plan 4.7, 11.1 Zeile R3):
/// Bühnenhöhe je Modus und Breite, Rückfallwahl, iPad-Aufteilung, Auslauf, Knopfreihe.
@Suite("HomeStageMetrics — Bühnenhöhe je Modus (B-898 R3)")
struct HomeStageHeightTests {
    private static let phoneWidths: [CGFloat] = [375, 393, 402, 430, 440]

    /// Infoblock bei Standardschrift: Titelblock 140, Wertungen 32, Knopf 48 (S) beziehungsweise 56, zwei Abstände.
    private static func block(_ metrics: HomeStageMetrics) -> CGFloat {
        140 + 32 + (metrics.grid.widthClass == .s ? 48 : 56) + 2 * metrics.headerBlocks
    }

    @Test func theInfoBlockHasTheHeightsOfTheDetailHead() {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
            for width in [CGFloat(393), 820] {
                let stage = HomeStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: 900, dynamicTypeSize: size)
                let detail = DetailStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: 900, dynamicTypeSize: size)
                // Die Detailseite gönnt dem Titel bei Bedienungshilfe-Schrift eine dritte Zeile, wenn sie passt.
                let extra = CGFloat(detail.titleLineLimit - 2) * StageTextMetrics.titleLineHeight(size)
                #expect(stage.titleBlockHeight + extra == detail.titleBlockHeight)
                #expect(stage.ratingRowHeight == detail.ratingRowHeight)
                #expect(stage.actionRowHeight == detail.actionRowHeight)
                #expect(stage.controls == detail.controls)
            }
        }
        let phone = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 769)
        #expect(phone.infoBlockHeight == Self.block(phone))
    }

    @Test func sceneOnPhoneEndsJustBeforeTheFirstRowTitle() {
        // 393 × 852, sichtbar 769: Reihenabstand 32 und eine Titelzeile 24 bleiben frei.
        #expect(HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 769).imageHeight == 713)
        for width in Self.phoneWidths {
            let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: 2_000)
            #expect(metrics.imageHeight == width * 1.9, "Breite \(width)")
        }
    }

    /// B-974: „Abspielen“ ist ohne Scrollen sichtbar — Standardschrift ab 375 × 667, bis xxxLarge ab 393 × 852.
    @Test(arguments: [(375, 618, .large), (393, 769, .large), (393, 769, .xxxLarge), (440, 873, .xxxLarge)]
        as [(CGFloat, CGFloat, DynamicTypeSize)])
    func thePlayButtonIsVisibleWithoutScrolling(width: CGFloat, visible: CGFloat, size: DynamicTypeSize) {
        for arrangement in [HomeStageMetrics.Arrangement.scene, .poster] {
            let metrics = HomeStageMetrics(
                arrangement: arrangement, windowWidth: width, visibleHeight: visible, dynamicTypeSize: size
            )
            #expect(metrics.stageHeight - HomeStageMetrics.dotsBand <= visible, "\(arrangement) \(width)")
        }
    }

    /// Kinobühne (2026-12-21): Im schmalen Fenster ist die Plakat-Bühne so hoch wie die Szenenbild-Bühne; das Plakat
    /// steht unbeschnitten in voller Breite und wird nur eingepasst, wenn es höher als die Bühne wäre.
    @Test func narrowPosterStageIsTheSceneStageAndThePosterIsFittedOnlyWhenTaller() {
        for visible in [CGFloat(2_000), 769, 300] {
            let poster = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: visible)
            let scene = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: visible)
            #expect(poster.stageHeight == scene.stageHeight, "sichtbar \(visible)")
            #expect(poster.imageHeight == min(393 * 1.5, scene.stageHeight))
        }
        #expect(!HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 2_000).isImageLimited)
        let phone = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 769)
        #expect(phone.stageHeight == 713 && phone.imageHeight == 393 * 1.5 && !phone.isImageLimited)
        #expect(phone.titleOverlap == 0)
        let short = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 300)
        #expect(short.isImageLimited && short.imageHeight == short.stageHeight)
    }

    /// Beide Darstellungen nehmen im breiten Fenster gleich viel Platz ein (B-974).
    @Test(arguments: [(744, 1_133, 24), (834, 1_194, 98), (1_024, 1_366, 98), (1_194, 834, 98), (1_180, 820, 98)]
        as [(CGFloat, CGFloat, CGFloat)])
    func wideSceneIsAsHighAsTheSplitStage(width: CGFloat, visible: CGFloat, top: CGFloat) {
        let scene = HomeStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: visible, topInset: top)
        let split = HomeStageMetrics(arrangement: .split, windowWidth: width, visibleHeight: visible, topInset: top)
        #expect(split.arrangement == .split)
        #expect(scene.stageHeight == split.stageHeight)
        #expect(scene.stageHeight <= visible)
        #expect(scene.textBlockWidth == scene.grid.columnSpanWidth(6))
        // Der Infoblock steht neben dem Plakat und läuft nie über dessen Oberkante.
        #expect(split.infoBlockHeight <= split.splitPosterSize.height)
    }

    @Test func wideSceneNeverExceedsTheVisibleHeight() {
        let low = HomeStageMetrics(arrangement: .scene, windowWidth: 1_180, visibleHeight: 420)
        #expect(low.imageHeight == 420)
    }

    @Test func theFirstRowStartsAtAFixedDistance() {
        #expect(HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 2_000).grid.stageToFirstSection == 32)
        #expect(HomeStageMetrics(arrangement: .poster, windowWidth: 820, visibleHeight: 5_000).grid.stageToFirstSection == 40)
    }

    @Test func heightNeverDependsOnContentOnlyOnWidthHeightAndTypeSize() {
        // Gleiche Eingaben, gleiche Maße — es gibt keinen Inhalt in der Rechnung (B-427).
        let first = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 700)
        let second = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 700)
        #expect(first == second)
        // Ohne Messung (Höhe 0) fällt die Begrenzung weg, die Rechnung bleibt endlich und nie negativ.
        let unmeasured = HomeStageMetrics(arrangement: .poster, windowWidth: 393)
        #expect(unmeasured.imageHeight == 393 * 1.5)
    }

    @Test func dotsSitAtTheFootOfTheStage() {
        for arrangement in [HomeStageMetrics.Arrangement.scene, .poster, .split] {
            #expect(HomeStageMetrics(arrangement: arrangement, windowWidth: 820, visibleHeight: 1_100).dotsBottomInset == 8)
        }
    }
}

@Suite("HomeStageMetrics — iPad zweigeteilt und Rückfall der Aufteilung (B-898 R3, A15)")
struct HomeStageSplitTests {
    @Test func posterTakesFiveOfTwelveColumnsAndFillsItsColumnWithoutBars() {
        let metrics = HomeStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_100)
        let grid = GridMetrics(windowWidth: 820)
        #expect(metrics.arrangement == .split)
        #expect(metrics.splitPosterColumns == 5)
        #expect(metrics.splitPosterSize.width == grid.columnSpanWidth(5))
        // Die Spaltenhöhe ist die Plakathöhe (2:3): keine Balken, kein Zuschnitt.
        #expect(metrics.splitPosterSize.height == metrics.splitPosterSize.width * 1.5)
        // Text auf 6 Spalten wie im Szenenbild, Plakat auf 5: dazwischen bleibt genau eine Spalte frei.
        #expect(metrics.textBlockWidth == grid.columnSpanWidth(6))
        let gap = metrics.splitPosterLeading - metrics.contentLeading - metrics.textBlockWidth
        #expect(abs(gap - (grid.columnSpanWidth(1) + 2 * grid.columnGap)) < 0.001)
    }

    @Test func heightIsConstantAndGrowsOnlyWithTheSafeAreaInset() {
        let flat = HomeStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_100, topInset: 24)
        let high = HomeStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_100, topInset: 145)
        #expect(high.stageHeight - flat.stageHeight == CGFloat(145 - 24))
        // Wortmarkenband 56 + Plakat (Breite × 1,5) + Seitenpunkte-Band 32 — kein Zuschlag.
        #expect(flat.stageHeight == 24 + 56 + flat.splitPosterSize.width * 1.5 + 32)
        #expect(flat.imageHeight == 0)
    }

    /// iPad hoch: 744 × 1133, 820 × 1180, 834 × 1194, 1024 × 1366 — Bühne plus Titel der ersten Reihe
    /// (Reihenabstand + eine Titelzeile) passen ins Fenster, es bleibt bei 5 Spalten.
    @Test(arguments: [(744, 1_133), (820, 1_180), (834, 1_194), (1_024, 1_366)] as [(CGFloat, CGFloat)])
    func fiveColumnsFitTheCommonPortraitIPads(width: CGFloat, height: CGFloat) {
        let metrics = HomeStageMetrics(arrangement: .split, windowWidth: width, visibleHeight: height, topInset: 24)
        #expect(metrics.splitPosterColumns == 5, "Breite \(width)")
        #expect(metrics.stageHeight == 24 + 56 + metrics.splitPosterSize.width * 1.5 + 32)
        #expect(metrics.stageHeight + metrics.grid.stageToFirstSection + 24 <= height, "Bühne \(metrics.stageHeight)")
        #expect(metrics.textBlockWidth == metrics.grid.columnSpanWidth(6))
    }

    @Test func fallsBackToFourColumnsWhenTheStageAndTheFirstRowTitleDoNotFit() {
        // Flaches Fenster, zu niedrig für die bildschirmfüllende Bühne.
        let tight = HomeStageMetrics(arrangement: .split, windowWidth: 744, visibleHeight: 370, topInset: 24)
        #expect(!tight.fillsWindow && tight.splitPosterColumns == 4)
        #expect(tight.splitPosterSize.width == tight.grid.columnSpanWidth(4))
        #expect(tight.textBlockWidth == tight.grid.columnSpanWidth(6))
        #expect(tight.stageHeight == 24 + 56 + tight.splitPosterSize.width * 1.5 + 32)
        #expect(HomeStageMetrics(arrangement: .split, windowWidth: 744, visibleHeight: 800, topInset: 24).splitPosterColumns == 5)
        // Ohne Messung (Höhe 0) gelten die 5 Spalten.
        #expect(HomeStageMetrics(arrangement: .split, windowWidth: 744).splitPosterColumns == 5)
    }

    @Test func splitHasTextOnTheLeftInSixColumns() {
        let metrics = HomeStageMetrics(arrangement: .split, windowWidth: 1_024, visibleHeight: 1_300)
        #expect(metrics.textBlockWidth == metrics.grid.columnSpanWidth(6))
        #expect(metrics.stageHeight == metrics.splitContentHeight)
    }

    @Test func fallsBackToTheSinglePosterInANarrowWindowAndOnAccessibilitySizes() {
        // Klasse S (iPad im Slide Over): zwei Spalten haben keinen Platz.
        #expect(HomeStageMetrics(arrangement: .split, windowWidth: 507, visibleHeight: 900).arrangement == .poster)
        // Bedienungshilfe-Schrift im hohen Fenster: Text neben dem Plakat hat keinen Platz.
        for size in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
            let metrics = HomeStageMetrics(
                arrangement: .split, windowWidth: 820, visibleHeight: 1_100, dynamicTypeSize: size
            )
            #expect(metrics.arrangement == .poster, "\(size)")
        }
        #expect(HomeStageMetrics(arrangement: .split, windowWidth: 520, visibleHeight: 900).arrangement == .split)
        #expect(HomeStageMetrics(
            arrangement: .split, windowWidth: 820, visibleHeight: 1_100, dynamicTypeSize: .xxxLarge
        ).arrangement == .split)
    }

    /// B-974: Reicht die Spalte neben dem Plakat nicht für den Infoblock, steht er unter dem Plakat.
    @Test func fallsBackToThePosterWhenTheColumnIsTooLowForTheInfoBlock() {
        #expect(HomeStageMetrics(
            arrangement: .split, windowWidth: 520, visibleHeight: 900, dynamicTypeSize: .xLarge
        ).arrangement == .poster)
    }

    @Test func theSplitStageHasACoveredGroundInsteadOfAFade() {
        let metrics = HomeStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_100, topInset: 24)
        #expect(metrics.fade(scheme: .dark, increasedContrast: false) == nil)
        #expect(metrics.splitCover(scheme: .light, increasedContrast: false) == 0.85)
        #expect(abs(metrics.splitSolidStart * metrics.stageHeight - (metrics.stageHeight - 32)) < 0.001)
    }
}

@Suite("HomeStageMetrics — Schriftgrößen und Textblock (B-898 R3)")
struct HomeStageTypeSizeTests {
    @Test func wideSceneKeepsTheTextInTheSixColumnBlockWithoutAButtonRow() {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 1_180, visibleHeight: 820)
        #expect(metrics.textBlockWidth == GridMetrics(windowWidth: 1_180).columnSpanWidth(6))
        #expect(metrics.stageHeight == metrics.imageHeight)
    }

    @Test func phoneTextUsesTheFullContentWidth() {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 2_000)
        #expect(metrics.textBlockWidth == metrics.grid.contentWidth)
    }

    @Test func genreDropsAtAccessibilitySizesOnly() {
        #expect(!HomeStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: .xxxLarge).dropsGenre)
        #expect(HomeStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: .accessibility1).dropsGenre)
    }

    @Test func theInfoBlockGrowsInStepsWithTheTypeSizeAndStaysOnTheScale() {
        let sizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        var previous: CGFloat = 0
        for size in sizes {
            let height = HomeStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: size).infoBlockHeight
            #expect(height.truncatingRemainder(dividingBy: 4) == 0, "\(size): \(height)")
            #expect(height >= previous, "\(size) ist kleiner als die Stufe davor")
            previous = height
        }
    }

    @Test func staticMetricsLieOnTheGrid() {
        for value in [
            HomeStageMetrics.dotsBand, HomeStageMetrics.wordmarkBand, HomeStageMetrics.fallbackBlurRadius
        ] {
            #expect(value.truncatingRemainder(dividingBy: 4) == 0, "\(value)")
        }
        #expect(HomeStageMetrics.dotsBand == 32)
        #expect(HomeStageMetrics.wordmarkBand == 56)
    }
}

@Suite("HomeStageMetrics — Auslauf (B-898 R3, Plan 5.2)")
struct HomeStageFadeTests {
    @Test func sceneFadeCoversTheTextBlockInBothSchemes() throws {
        for scheme in [ColorScheme.dark, .light] {
            let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 2_000)
            let fade = try #require(metrics.fade(scheme: scheme, increasedContrast: false))
            let textTop = (metrics.imageHeight - metrics.infoBlockHeight - HomeStageMetrics.dotsBand) / metrics.imageHeight
            let required = ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: false)
            #expect(fade.coverage(at: textTop) >= required - 0.0001, "\(scheme)")
            #expect(fade.coverage(at: 1) == 1)
        }
    }

    @Test func increasedContrastRaisesTheCoverage() throws {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 2_000)
        let normal = try #require(metrics.fade(scheme: .dark, increasedContrast: false))
        let high = try #require(metrics.fade(scheme: .dark, increasedContrast: true))
        let textTop = (metrics.imageHeight - metrics.infoBlockHeight - HomeStageMetrics.dotsBand) / metrics.imageHeight
        #expect(high.coverage(at: textTop) > normal.coverage(at: textTop))
    }

    /// B-992: Das Plakat bleibt bis kurz über dem Infoblock unberührt; an dessen Oberkante gilt die Leseregel. Nur im
    /// breiten Fenster — das schmale ist Kinobühne (`CinemaStageTests`).
    @Test(arguments: [(1_180, 700), (820, 1_100), (744, 1_133)] as [(CGFloat, CGFloat)])
    func posterFadeEndsInsideTheInfoBlock(width: CGFloat, visible: CGFloat) throws {
        for scheme in [ColorScheme.dark, .light] {
            let metrics = HomeStageMetrics(arrangement: .poster, windowWidth: width, visibleHeight: visible)
            let fade = try #require(metrics.fade(scheme: scheme, increasedContrast: false))
            let infoTop = metrics.stageHeight - HomeStageMetrics.dotsBand - metrics.infoBlockHeight
            #expect(abs(infoTop - (metrics.imageHeight - metrics.titleOverlap)) < 1e-9)
            #expect(fade.coverage(at: 0.7) == 0)
            #expect(fade.coverage(at: 1) == 1)
            let required = ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: false)
            #expect(fade.coverage(at: infoTop / metrics.imageHeight) >= required - 1e-9)
        }
    }

    @Test func fadeStaysTheSameForEveryTitleBecauseItOnlyDependsOnTheMetrics() throws {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 2_000)
        let first = try #require(metrics.fade(scheme: .dark, increasedContrast: false))
        let second = try #require(metrics.fade(scheme: .dark, increasedContrast: false))
        #expect(first == second)
    }
}

@Suite("HomeStageMetrics — Rückfall der Bildwahl (B-898 R3)")
struct HomeStageImageFallbackTests {
    private func item(poster: String? = nil, backdrop: String? = nil, provider: String? = nil) -> CatalogItem {
        CatalogItem(
            title: "Titel", year: "2026", genre: "Drama", kind: .film,
            gradientTop: .gray, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop, providerBackdropURLString: provider
        )
    }

    @Test func sceneUsesTheBackdropThenTheFittedPosterThenNothing() {
        #expect(HomeStageMetrics.sceneImage(for: item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg"))
            == .fill("https://x/b.jpg"))
        #expect(HomeStageMetrics.sceneImage(for: item(poster: "https://x/p.jpg", provider: "https://x/q.jpg"))
            == .fill("https://x/q.jpg"))
        #expect(HomeStageMetrics.sceneImage(for: item(poster: "https://x/p.jpg")) == .fitted("https://x/p.jpg"))
        #expect(HomeStageMetrics.sceneImage(for: item()) == .none)
    }

    @Test func aDeadAddressMovesOnToTheNextCandidate() {
        let dead: (String) -> Bool = { $0 == "https://x/b.jpg" }
        #expect(HomeStageMetrics.sceneImage(
            for: item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg"), isUnavailable: dead
        ) == .fitted("https://x/p.jpg"))
        #expect(HomeStageMetrics.posterImage(for: item(poster: "https://x/b.jpg"), isUnavailable: dead) == nil)
    }

    @Test func posterAndSplitStagesNeverShowABackdrop() {
        let both = item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")
        #expect(HomeStageMetrics.posterImage(for: both) == "https://x/p.jpg")
        #expect(HomeStageMetrics.posterImage(for: item(backdrop: "https://x/b.jpg")) == nil)
    }

    @Test func imageRequestsCarryAddressSizeAndMode() throws {
        let scene = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 2_000)
        let fill = try #require(scene.imageRequest(for: item(backdrop: "https://x/b.jpg")))
        #expect(fill.fillsTarget)
        #expect(fill.size == CGSize(width: 393, height: scene.imageHeight))
        let fitted = try #require(scene.imageRequest(for: item(poster: "https://x/p.jpg")))
        #expect(!fitted.fillsTarget)
        #expect(fitted.size.height == scene.imageHeight)
        #expect(abs(fitted.size.width * 1.5 - fitted.size.height) < 0.001)
        #expect(scene.imageRequest(for: item()) == nil)

        let split = HomeStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_100)
        let posterRequest = try #require(split.imageRequest(for: item(poster: "https://x/p.jpg")))
        #expect(posterRequest.size == split.splitPosterSize)
    }

    @Test func theHeightDoesNotChangeWhenASlideHasNoImage() {
        // Die Testfolge „Szenenbild → nur Plakat → kein Bild": gleiche Bühne, gleiche Bildhöhe, gleiche
        // Knopfreihe — die Rechnung kennt die Folie gar nicht.
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 700)
        let heights = [item(backdrop: "https://x/b.jpg"), item(poster: "https://x/p.jpg"), item()].map { _ in
            metrics.stageHeight
        }
        #expect(Set(heights).count == 1)
    }
}

@Suite("HomeStageMetrics — eine Konstruktion für Rendern und Vorwärmen")
struct HomeStagePreheatTests {
    private func item() -> CatalogItem {
        CatalogItem(
            title: "Titel", year: "2026", genre: "Drama", kind: .film,
            gradientTop: .gray, gradientBottom: .black, posterURLString: "https://x/p.jpg"
        )
    }

    @Test func viewportInitAddsTheSafeAreaToTheVisibleHeight() {
        let viewport = HomeStageMetrics(
            arrangement: .poster, viewport: CGSize(width: 375, height: 598), topInset: 20, dynamicTypeSize: .large
        )
        let direct = HomeStageMetrics(arrangement: .poster, windowWidth: 375, visibleHeight: 618, topInset: 20)
        #expect(viewport == direct)
        // Ohne Messung (Höhe 0) keine Begrenzung.
        #expect(HomeStageMetrics(
            arrangement: .poster, viewport: CGSize(width: 375, height: 0), topInset: 20, dynamicTypeSize: .large
        ).imageHeight == 375 * 1.5)
    }

    /// 375 × 667 mit Sicherheitsrand: Das höhenbegrenzte Plakat bestellt beim Vorwärmen dasselbe wie die
    /// Bühne beim Zeichnen — Adresse, Größe, Einpassung.
    @Test func preheatRequestEqualsTheRenderedRequestForAHeightLimitedPoster() throws {
        let viewport = CGSize(width: 375, height: 480)
        func metrics(windowWidth: CGFloat) -> HomeStageMetrics {
            HomeStageMetrics(
                arrangement: .poster, viewport: CGSize(width: windowWidth, height: viewport.height),
                topInset: 20, dynamicTypeSize: .large
            )
        }
        let rendered = metrics(windowWidth: viewport.width)
        #expect(rendered.isImageLimited)
        let rendering = try #require(rendered.imageRequest(for: item()))
        // Vorwärmen: Breite des größten Fensters = dieses Fenster.
        let preheat = try #require(metrics(windowWidth: 375).imageRequest(for: item()))
        #expect(preheat == rendering)
        #expect(!preheat.fillsTarget)
        #expect(preheat.size.height == rendered.imageHeight)
        // Mehrfenster: Das Szenenbild eines breiteren Fensters bestellt seine eigene Breite.
        func scene(windowWidth: CGFloat) -> HomeStageMetrics {
            HomeStageMetrics(
                arrangement: .scene, viewport: CGSize(width: windowWidth, height: 2_000),
                topInset: 20, dynamicTypeSize: .large
            )
        }
        let backdrop = item().withBackdrop("https://x/b.jpg")
        let narrow = try #require(scene(windowWidth: 375).imageRequest(for: backdrop))
        let wide = try #require(scene(windowWidth: 440).imageRequest(for: backdrop))
        #expect(narrow.size.width == 375 && wide.size.width == 440)
    }

    @Test func tinyBackdropKeepsTheAspectAndHasTheConfiguredWidth() throws {
        let context = try #require(CGContext(
            data: nil, width: 200, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let source = try #require(context.makeImage())
        let tiny = try #require(SoftPosterBackdrop.tinyVersion(of: source, width: 48))
        #expect(tiny.width == 48)
        #expect(tiny.height == 72)
        #expect(SoftPosterBackdrop.tinyVersion(of: source, width: 0) == nil)
        #expect(SoftPosterBackdrop.tinyWidth == 48)
    }
}

@Suite("HomeStageMetrics — seitlicher Sicherheitsrand (iPhone Duo, iPhone quer, R3)")
struct HomeStageSafeInsetTests {
    private func item(poster: String? = "https://x/p.jpg", backdrop: String? = nil) -> CatalogItem {
        CatalogItem(
            title: "Titel", year: "2026", genre: "Drama", kind: .film,
            gradientTop: .gray, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop
        )
    }

    /// Duo zugeklappt: 466 breit, rechts 86 Tab-Leiste — sichere Breite 380.
    private var duo: HomeStageMetrics {
        HomeStageMetrics(arrangement: .poster, windowWidth: 380, visibleHeight: 678, leadingInset: 0, trailingInset: 86)
    }

    @Test func theDrawnWidthIncludesBothSafeAreaInsets() {
        #expect(duo.drawnWidth == 466)
        #expect(duo.grid.windowWidth == 380)
        let landscape = HomeStageMetrics(
            arrangement: .scene, windowWidth: 750, visibleHeight: 402, leadingInset: 62, trailingInset: 62
        )
        #expect(landscape.drawnWidth == 874)
        #expect(HomeStageMetrics(arrangement: .poster, windowWidth: 393).drawnWidth == 393)
    }

    @Test func theDuoPosterIsHeightLimitedBecauseOfTheDrawnWidth() throws {
        // Mit der sicheren Breite gerechnet (380 × 1,5 = 570) wäre es nicht begrenzt gewesen.
        #expect(duo.isImageLimited)
        let scene = HomeStageMetrics(arrangement: .scene, windowWidth: 380, visibleHeight: 678, leadingInset: 0, trailingInset: 86)
        #expect(duo.stageHeight == scene.stageHeight, "Kinobühne: so hoch wie die Szenenbild-Bühne")
        #expect(duo.imageHeight == duo.stageHeight)
        let request = try #require(duo.imageRequest(for: item()))
        #expect(!request.fillsTarget, "eingepasst, nie gefüllt")
        #expect(request.size.width <= duo.drawnWidth, "nie breiter als die Bildfläche")
        #expect(request.size.height == duo.imageHeight)
        #expect(abs(request.size.width * 1.5 - request.size.height) < 0.001)
    }

    @Test func aFillingImageRequestCoversTheWholeDrawnWidth() throws {
        let scene = HomeStageMetrics(
            arrangement: .scene, windowWidth: 380, visibleHeight: 2_000, leadingInset: 0, trailingInset: 86
        )
        let request = try #require(scene.imageRequest(for: item(poster: nil, backdrop: "https://x/b.jpg")))
        #expect(request.fillsTarget)
        #expect(request.size.width == 466)
        #expect(scene.imageHeight == 466 * 1.9)
    }

    @Test func theLandscapePhonePosterIsLimitedAndFitted() throws {
        let metrics = HomeStageMetrics(
            arrangement: .poster, windowWidth: 750, visibleHeight: 402, leadingInset: 62, trailingInset: 62
        )
        #expect(metrics.drawnWidth == 874)
        #expect(metrics.isImageLimited)
        #expect(metrics.imageHeight == 402 * HomeStageMetrics.widePosterMaxHeightShare)
        let request = try #require(metrics.imageRequest(for: item()))
        #expect(request.size.width < metrics.drawnWidth)
    }

    @Test func contentSitsInsideTheSafeAreaSymmetrically() {
        for (leading, trailing) in [(CGFloat(0), CGFloat(86)), (62, 62), (0, 0)] {
            let metrics = HomeStageMetrics(
                arrangement: .poster, windowWidth: 380, visibleHeight: 678, leadingInset: leading, trailingInset: trailing
            )
            #expect(metrics.contentLeading == leading + metrics.grid.margin)
            // Der Text endet an der rechten Randlinie des sicheren Bereichs.
            let rowRight = metrics.contentLeading + metrics.textBlockWidth
            #expect(abs(rowRight - (metrics.drawnWidth - trailing - metrics.grid.margin)) < 0.001, "\(leading)/\(trailing)")
        }
    }

    @Test func preheatAndRenderAgreeWithSafeInsets() throws {
        func make() -> HomeStageMetrics {
            HomeStageMetrics(
                arrangement: .poster, viewport: CGSize(width: 380, height: 678), topInset: 0,
                horizontalInsets: (0, 86), dynamicTypeSize: .large
            )
        }
        #expect(make() == duo)
        #expect(try #require(make().imageRequest(for: item())) == (try #require(duo.imageRequest(for: item()))))
    }
}

@Suite("HomeStageMetrics — kurzes Querfenster mit großer Schrift, Fenster je Geometrie")
struct HomeStageShortWindowTests {
    @Test func sceneImageGrowsToHoldTheTextBlockAtAX5InAShortWideWindow() {
        // Breites Raster, nur 300 pt sichtbar: 62 % wären 186 pt, der Titelblock braucht mehr.
        let metrics = HomeStageMetrics(
            arrangement: .scene, windowWidth: 820, visibleHeight: 300, dynamicTypeSize: .accessibility5
        )
        let needed = metrics.topInset + HomeStageMetrics.wordmarkBand + metrics.infoBlockHeight + HomeStageMetrics.dotsBand
        #expect(metrics.imageHeight >= needed, "Bild \(metrics.imageHeight) statt mindestens \(needed)")
        #expect(metrics.imageHeight > 300, "überstimmt die sichtbare Höhe")
    }

    @Test func evenAtStandardSizeTheImageHoldsTheTextBlockInAVeryShortWindow() {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 820, visibleHeight: 200)
        #expect(metrics.imageHeight == HomeStageMetrics.wordmarkBand + metrics.infoBlockHeight + HomeStageMetrics.dotsBand)
    }

    #if DEBUG
    @Test func theWhiteStageSampleIsALocalWhiteSceneImage() throws {
        let item = EnrichedDemoData.whiteStageItem
        let address = try #require(item.backdropURLString)
        let url = try #require(URL(string: address))
        #expect(url.isFileURL && FileManager.default.fileExists(atPath: url.path))
        #expect(HomeStageMetrics.sceneImage(for: item) == .fill(address))
    }
    #endif

    @Test func eachWindowOrdersWithItsOwnGeometryOnly() throws {
        let item = CatalogItem(
            title: "T", year: "2026", genre: "D", kind: .film, gradientTop: .gray, gradientBottom: .black,
            posterURLString: "https://x/p.jpg"
        )
        func request(width: CGFloat, height: CGFloat) throws -> HomeStageMetrics.ImageRequest {
            let metrics = HomeStageMetrics(
                arrangement: .poster, viewport: CGSize(width: width, height: height), topInset: 20,
                dynamicTypeSize: .large
            )
            return try #require(metrics.imageRequest(for: item))
        }
        let small = try request(width: 375, height: 600)
        let large = try request(width: 440, height: 900)
        #expect(small != large)
        // Breite des einen mit der Höhe des anderen wäre ein dritter, falscher Auftrag.
        let mixed = try request(width: 440, height: 600)
        #expect(mixed != large)
        // Kinobühne: Die Bühnenhöhe hängt an der Fensterhöhe; das breitere Fenster passt sein Plakat in diese Höhe ein,
        // das schmale steht unbeschnitten in voller Breite.
        #expect(small.size == CGSize(width: 375, height: 562.5))
        #expect(mixed.size == CGSize(width: 376, height: 564), "eingepasst in die eigene Bühnenhöhe")
    }
}
