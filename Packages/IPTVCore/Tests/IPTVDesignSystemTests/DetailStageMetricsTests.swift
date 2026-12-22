import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Reine Rechnungen des Detailkopfs auf iPhone und iPad (B-898 R5a, Plan R5 Abschnitt 3, 4 und
/// Fassung 2): Aufbau nach Fensterbreite, Kopfhöhen, Auslauf, Rückfälle, Bildauftrag, Standbilder.
@Suite("DetailStageMetrics — Konstanten und Höhen (B-898 R5a)")
struct DetailStageHeightTests {
    private static let phoneWidths: [CGFloat] = [320, 375, 393, 402, 430, 440, 466]
    private static let sizes: [DynamicTypeSize] = [.xSmall, .large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5]

    @Test func constantsSitOnTheScale() {
        for value in [DetailStageMetrics.topBand, DetailStageMetrics.ratingRowContentHeight, DetailStageMetrics.toolbarHalfHeight] {
            #expect(value.truncatingRemainder(dividingBy: 4) == 0, "\(value) ist kein Vielfaches von 4")
        }
        #expect(DetailStageMetrics.ratingRowContentHeight == 32)
        #expect(DetailStageMetrics.ratingRowHitHeight == 44)
    }

    @Test func theTitleBlockIs140AtStandardTypeAndComesFromTheSharedTable() {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393)
        #expect(metrics.titleBlockHeight == 140)
        #expect(metrics.titleBlockHeight == StageTextMetrics.textContentHeight(.large))
        for size in Self.sizes {
            let detail = DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: size)
            let extra = CGFloat(detail.titleLineLimit - 2) * StageTextMetrics.titleLineHeight(size)
            #expect(detail.titleBlockHeight == StageTextMetrics.textContentHeight(size) + extra, "\(size)")
        }
    }

    /// Befund aus den Abnahmebildern (R5b): Die Knopfreihe stand bei AX3/AX5 fest auf 48, die Beschriftung
    /// wuchs und wurde gequetscht. Die Höhe folgt der Schriftrolle des Knopfs plus Innenabstand, mit 48
    /// (Klasse S) beziehungsweise 56 als Mindestwert; Kopfrechnung und Knopf lesen dieselbe Höhe.
    @Test func theButtonRowGrowsWithTheLabelFontAndNeverShrinksBelowTheMinimum() {
        for width: CGFloat in [393, 820] {
            let minimum: CGFloat = width < 520 ? 48 : 56
            var previous: CGFloat = 0
            for size in Self.sizes {
                let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: width, dynamicTypeSize: size)
                let line = StageTextMetrics.actionLineHeight(size)
                #expect(metrics.actionRowHeight >= minimum, "\(width) \(size)")
                #expect(
                    metrics.actionRowHeight >= line + 2 * StageTextMetrics.actionPadding,
                    "\(width) \(size): \(metrics.actionRowHeight) trägt die Zeile \(line) nicht"
                )
                #expect(metrics.actionRowHeight >= previous, "\(width) \(size): die Höhe darf mit der Schrift nie schrumpfen")
                #expect(metrics.controls.buttonHeight == metrics.actionRowHeight, "\(width) \(size): der Knopf hat eine andere Höhe als die Reihe")
                previous = metrics.actionRowHeight
            }
        }
        // Standardschrift unverändert; bei AX5 deutlich höher.
        #expect(DetailStageMetrics(arrangement: .scene, windowWidth: 393).actionRowHeight == 48)
        #expect(DetailStageMetrics(arrangement: .scene, windowWidth: 820).actionRowHeight == 56)
        #expect(DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: .accessibility5).actionRowHeight > 48)
    }

    /// Befund aus den Abnahmebildern (R5c, AX3/AX5): „Fortsetzen · noch 31…" stand abgeschnitten, obwohl die Reihe
    /// die volle Breite hat. Bei Bedienungshilfe-Schrift darf die Beschriftung auf **zwei Zeilen** umbrechen; die
    /// Höhe der Reihe ist dann zwei Zeilen der Knopfschrift plus Innenabstand. Bis xxxLarge bleibt es bei einer Zeile.
    @Test func accessibilitySizesReserveTwoLabelLinesPlusPaddingAndOthersStayOnOne() {
        for size in Self.sizes {
            let lines = StageTextMetrics.actionLineCount(size)
            #expect(lines == (size.isAccessibilitySize ? 2 : 1), "\(size)")
            for width: CGFloat in [393, 820] {
                let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: width, dynamicTypeSize: size)
                let minimum: CGFloat = width < 520 ? 48 : 56
                let expected = max(
                    minimum,
                    CGFloat(lines) * StageTextMetrics.actionLineHeight(size) + 2 * StageTextMetrics.actionPadding
                )
                #expect(metrics.actionRowHeight == expected, "\(width) \(size): \(metrics.actionRowHeight) statt \(expected)")
                #expect(metrics.controls.buttonHeight == expected, "\(width) \(size): Knopf")
                if !size.isAccessibilitySize {
                    #expect(metrics.actionRowHeight == minimum, "\(width) \(size): bis xxxLarge bleibt es beim Mindestwert")
                }
                if size.isAccessibilitySize {
                    #expect(
                        metrics.actionRowHeight >= 2 * StageTextMetrics.actionLineHeight(size) + 2 * StageTextMetrics.actionPadding,
                        "\(width) \(size): zwei Zeilen plus Innenabstand"
                    )
                }
            }
        }
        // Kopf und Unterkante der Knopfreihe lesen dieselbe (größere) Höhe: nichts springt.
        let ax5 = DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: .accessibility5)
        #expect(ax5.actionRowHeight == 2 * StageTextMetrics.actionLineHeight(.accessibility5) + 2 * StageTextMetrics.actionPadding)
        #expect(ax5.headHeight >= ax5.actionRowBottom)
    }

    @Test func ratingRowAndButtonRowHaveFixedHeights() {
        let phone = DetailStageMetrics(arrangement: .scene, windowWidth: 393)
        #expect(phone.ratingRowHeight == 32)
        #expect(phone.actionRowHeight == 48)
        let pad = DetailStageMetrics(arrangement: .scene, windowWidth: 820)
        #expect(pad.actionRowHeight == 56)
        // Die Wertungsreihe wächst mit der Schrift, nie mit dem Inhalt.
        let large = DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: .accessibility5)
        #expect(large.ratingRowHeight > phone.ratingRowHeight)
    }
}

// MARK: - Bildauftrag

@Suite("DetailStageMetrics — Bildauftrag, w780 und kleines Plakat (B-898 R5a)")
struct DetailStageImageTests {
    private static let w500 = "https://image.tmdb.org/t/p/w500/abc.jpg"
    private static let w780 = "https://image.tmdb.org/t/p/w780/abc.jpg"
    private static let scene = "https://image.tmdb.org/t/p/w1280/szene.jpg"

    @Test func theDetailPosterLoadsW780AndEverythingElseStaysUntouched() {
        #expect(DetailStageMetrics.detailPosterURL(Self.w500) == Self.w780)
        #expect(DetailStageMetrics.detailPosterURL(Self.w780) == Self.w780)
        let provider = "https://anbieter.example/cover.jpg"
        #expect(DetailStageMetrics.detailPosterURL(provider) == provider)
        #expect(DetailStageMetrics.detailPosterURL(Self.scene) == Self.scene)
        // Eine andere Quelle mit demselben Pfad bleibt unberührt.
        #expect(DetailStageMetrics.detailPosterURL("https://example.com/t/p/w500/x.jpg") == "https://example.com/t/p/w500/x.jpg")
        #expect(DetailStageMetrics.detailPosterURL("kein url") == "kein url")
    }

    @Test func sceneRequestFillsTheImageAreaAndKeepsTheOriginalAddress() throws {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 852)
        let request = try #require(metrics.imageRequest(scene: Self.scene, poster: Self.w500))
        #expect(request.urlString == Self.scene && request.originalURLString == Self.scene)
        #expect(request.fillsTarget && !request.isPoster)
        #expect(request.size == CGSize(width: 393, height: metrics.headHeight))
    }

    @Test func sceneWithoutASceneImageShowsThePosterFittedAndLoadsTheLargeAddress() throws {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 852)
        let request = try #require(metrics.imageRequest(scene: nil, poster: Self.w500))
        #expect(request.isPoster && !request.fillsTarget)
        #expect(request.urlString == Self.w780)
        // Die Bildkette meldet unter der Adresse, die sie vergeben hat.
        #expect(request.originalURLString == Self.w500)
        #expect(request.size == CGSize(width: 393, height: 393 * 1.5), "derselbe Platz wie im Plakat-Aufbau")
    }

    @Test func posterAndSplitNeverUseTheSceneImage() throws {
        let poster = DetailStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 2_000)
        #expect(poster.imageRequest(scene: Self.scene, poster: nil) == nil)
        let request = try #require(poster.imageRequest(scene: Self.scene, poster: Self.w500))
        #expect(request.isPoster)
        #expect(request.size == CGSize(width: 393, height: 393 * 1.5))
        let split = DetailStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_180)
        #expect(split.imageRequest(scene: Self.scene, poster: nil) == nil)
        #expect(try #require(split.imageRequest(scene: nil, poster: Self.w500)).size == split.sidePosterSize)
    }

    @Test func noAddressMeansNoRequestAndEmptyAddressesAreIgnored() {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393)
        #expect(metrics.imageRequest(scene: nil, poster: nil) == nil)
        #expect(metrics.imageRequest(scene: "", poster: "  ") == nil)
    }

    // MARK: Kleines Plakat

    @Test func theSmallPosterIsClassifiedBySourceWidthAndAnUnknownWidthCountsAsLarge() {
        #expect(DetailStageMetrics.isSmallPoster(sourcePixelWidth: 399))
        #expect(!DetailStageMetrics.isSmallPoster(sourcePixelWidth: 400))
        #expect(!DetailStageMetrics.isSmallPoster(sourcePixelWidth: nil), "unbekannt wie groß, kein Sprung")
        #expect(!DetailStageMetrics.isSmallPoster(sourcePixelWidth: 780))
    }

    /// Gegenprobe 1: kleines Original (300 px) bei großer Anforderung (Szene 393 × 3 = 1179 px breit):
    /// höchstens 2-fach in Displaypixeln, also 600 px = 200 pt bei Skala 3.
    @Test func aSmallOriginalIsEnlargedAtMostTwoFoldInDisplayPixels() {
        let fitted = CGSize(width: 393, height: 589.5)
        let size = DetailStageMetrics.smallPosterSize(
            fitted: fitted, sourcePixelSize: CGSize(width: 300, height: 450), displayScale: 3
        )
        #expect(abs(size.width - 200) < 0.001)
        #expect(abs(size.height - 300) < 0.001)
        #expect(size.width * 3 <= 2 * 300 + 0.001, "höchstens 2-fach")
        // Seitenverhältnis des Rahmens bleibt.
        #expect(abs(size.width / size.height - fitted.width / fitted.height) < 1e-9)
    }

    /// Gegenprobe 2: Ein großes Original (780 px), das klein angefordert wird (Karte 120 pt), ist
    /// nicht klein — die Klassifikation hängt an der Quelle, nicht an der Anforderung.
    @Test func aLargeOriginalRequestedSmallIsNotSmall() {
        #expect(!DetailStageMetrics.isSmallPoster(sourcePixelWidth: 780))
        // Und die Zweifachgrenze verkleinert eine Fläche nie, die ohnehin kleiner ist.
        let fitted = CGSize(width: 120, height: 180)
        let size = DetailStageMetrics.smallPosterSize(fitted: fitted, sourcePixelSize: CGSize(width: 780, height: 1_170), displayScale: 3)
        #expect(size == fitted)
    }

    @Test func smallPosterSizeIsRobustAgainstDegenerateInput() {
        let fitted = CGSize(width: 100, height: 150)
        #expect(DetailStageMetrics.smallPosterSize(fitted: fitted, sourcePixelSize: .zero, displayScale: 3) == fitted)
        #expect(DetailStageMetrics.smallPosterSize(fitted: fitted, sourcePixelSize: CGSize(width: 100, height: 150), displayScale: 0) == fitted)
    }
}

// MARK: - Standbilder der Folgen und Leiste

@Suite("DetailStageMetrics — Folgenbild und Navigationsleiste (B-898 R5a)")
struct DetailStageEpisodeAndBarTests {
    @Test func episodeArtworkIsTwoOfSixColumnsInClassSAndThreeOfTwelveOtherwise() {
        let phone = DetailStageMetrics(arrangement: .scene, windowWidth: 393)
        #expect(abs(phone.episodeArtworkSize.width - 109.7) < 0.1)
        #expect(abs(phone.episodeArtworkSize.height - 61.7) < 0.1)
        let pad = DetailStageMetrics(arrangement: .scene, windowWidth: 820)
        #expect(abs(pad.episodeArtworkSize.width - 177) < 0.5)
        #expect(abs(pad.episodeArtworkSize.height - 99.6) < 0.5)
        for metrics in [phone, pad] {
            #expect(abs(metrics.episodeArtworkSize.width / metrics.episodeArtworkSize.height - 16.0 / 9.0) < 1e-9)
        }
    }

    /// Die Leiste wechselt, wenn ihre Mitte die Mitte des Übergangs in die Seite erreicht — in beiden Darstellungen gleich;
    /// die Statusleiste darüber etwas später.
    @Test(arguments: [CGSize(width: 393, height: 852), CGSize(width: 1_180, height: 795)])
    func theBarsSwitchInTheMiddleOfTheTransition(window: CGSize) {
        for arrangement in [DetailStageMetrics.Arrangement.scene, .split] {
            let metrics = DetailStageMetrics(
                arrangement: arrangement, windowWidth: window.width, visibleHeight: window.height, topInset: 100, bottomInset: 25
            )
            let middle = metrics.stage.fillsWindow
                ? metrics.headHeight + metrics.grid.stageToFirstSection / 2 : metrics.headHeight - HomeStageMetrics.pageFootBand / 2
            #expect(metrics.navigationBarSwitchOffset == middle - 72)
            #expect(metrics.isUnderStatusBar(scrollOffset: metrics.navigationBarSwitchOffset))
            #expect(metrics.isUnderStatusBar(scrollOffset: middle - 25))
            #expect(!metrics.isUnderStatusBar(scrollOffset: middle - 23))
        }
    }

    @Test func leftAndRightMarginsAreSymmetricWithSideInsets() {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 750, visibleHeight: 402, leadingInset: 62, trailingInset: 62)
        #expect(metrics.contentLeading == 62 + metrics.grid.margin)
        #expect(metrics.contentTrailing == 62 + metrics.grid.margin)
        #expect(metrics.drawnWidth == 874)
    }
}
