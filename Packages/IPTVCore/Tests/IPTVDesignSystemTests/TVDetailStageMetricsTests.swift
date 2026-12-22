import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Reine Rechnungen der Detail-Bühne auf dem Apple TV (B-898 R6a, Plan R6 Abschnitt 4 und 7, mit dem
/// Nutzerentscheid F2: Der Fortschrittsbalken bleibt, der größte Block ist 632 pt hoch).
///
/// Sie tragen auch die Garantie der früheren Textbudgets (`tvMoviePlotLineLimit` und Verwandte):
/// „Der Textblock verlässt die Bühne nie, die Knopfreihe springt nie.“
@Suite("TVDetailStageMetrics — Maße der Detail-Bühne auf dem Apple TV (B-898 R6a)")
struct TVDetailStageMetricsTests {
    private static let screen = CGSize(width: 1_920, height: 1_080)

    private static func metrics(
        _ arrangement: TVDetailStageMetrics.Arrangement = .scene,
        screen: CGSize = screen, safeTop: CGFloat = 60, safeBottom: CGFloat = 60,
        rows: TVDetailStageMetrics.Rows = .all
    ) -> TVDetailStageMetrics {
        TVDetailStageMetrics(
            arrangement: arrangement, screen: screen, safeTop: safeTop, safeBottom: safeBottom,
            contentLeading: 80, rows: rows
        )
    }

    /// Alle sechzehn Kombinationen der vier wählbaren Zeilen.
    private static var allRows: [TVDetailStageMetrics.Rows] {
        (0..<16).map { bits in
            TVDetailStageMetrics.Rows(
                meta: bits & 1 != 0, ratings: bits & 2 != 0, description: bits & 4 != 0, progress: bits & 8 != 0
            )
        }
    }

    // MARK: Breiten

    @Test("Textblock: sechs Hilfsspalten, bei 1920 pt Breite 860 pt")
    func textBlockWidthIs860() {
        #expect(Self.metrics().textBlockWidth == 860)
        #expect(Self.metrics(.poster).textBlockWidth == 860)
    }

    @Test("Breite Zeile: im Szenenbild 1760 bis zur rechten Randlinie, im Plakat-Aufbau 1136")
    func wideRowWidths() {
        #expect(Self.metrics(.scene).wideRowWidth == 1_760)
        #expect(Self.metrics(.poster).wideRowWidth == 1_136)
    }

    @Test("Die breite Zeile endet im Plakat-Aufbau mindestens 40 pt vor dem Plakat")
    func wideRowStopsBeforeThePoster() {
        let metrics = Self.metrics(.poster)
        let posterLeft = metrics.screen.width - metrics.posterTrailing - metrics.posterSize.width
        #expect(metrics.contentLeading + metrics.wideRowWidth <= posterLeft - 40)
        #expect(metrics.contentLeading + metrics.wideRowWidth == posterLeft - 40)
        // Der Textblock liegt links davon.
        #expect(metrics.textBlockWidth <= metrics.wideRowWidth)
    }

    // MARK: Höhen

    @Test("Text mit allen Zeilen 456 pt (Überzeile, Titel, Meta, Wertung, Beschreibung)")
    func textHeightWithoutButtons() {
        let rows = TVDetailStageMetrics.Rows(meta: true, ratings: true, description: true)
        #expect(TVDetailStageMetrics.contentHeight(rows: rows) - 24 - 64 == 456)
    }

    @Test("Mit Knopfreihe 544 pt, mit Fortschrittsbalken 568 pt, größter Block mit zweiter Wertungszeile und Fußabstand 704 pt")
    func blockHeights() {
        let withoutProgress = TVDetailStageMetrics.Rows(meta: true, ratings: true, description: true)
        #expect(TVDetailStageMetrics.contentHeight(rows: withoutProgress) == 544)
        #expect(TVDetailStageMetrics.contentHeight(rows: .all) == 568)
        let metrics = Self.metrics()
        #expect(metrics.bottomInset == 64)
        #expect(metrics.textBlockHeight == 704)
        #expect(Self.metrics(rows: withoutProgress).textBlockHeight == 704, "der Auslauf rechnet immer mit dem größten Block")
    }

    @Test("Text-Oberkante des größten Blocks (mit zweiter Wertungszeile) bei y = 376; Bühne 1080 hoch")
    func textTop() {
        let metrics = Self.metrics()
        #expect(metrics.textTop == 376)
        #expect(metrics.stageHeight == 1_080)
    }

    @Test("Ohne Wertungsreihe und Fortschritt steht derselbe Block wie auf der Start-Bühne (464 pt)")
    func sharedRowHeightsMatchTheStartStage() {
        let rows = TVDetailStageMetrics.Rows(meta: true, ratings: false, description: true)
        let start = TVHomeStageMetrics(
            arrangement: .scene, screen: Self.screen, safeTop: 60, safeBottom: 60, contentLeading: 80
        )
        #expect(TVDetailStageMetrics.contentHeight(rows: rows) == start.contentHeight)
        #expect(TVDetailStageMetrics.titleGroupHeight
            == TVHomeStageMetrics.overlineHeight + TVHomeStageMetrics.textGap + TVHomeStageMetrics.titleHeight)
        #expect(Self.metrics().bottomInset == start.bottomInset)
    }

    @Test("Der Fußabstand ist mindestens der untere Sicherheitsrand und mindestens 64")
    func bottomInsetFollowsTheSafeArea() {
        #expect(Self.metrics(safeBottom: 0).bottomInset == 64)
        #expect(Self.metrics(safeBottom: 90).bottomInset == 90)
        #expect(Self.metrics(safeBottom: 90).textBlockHeight == 730)
    }

    /// Kernforderung des Plans: Die Knopfreihe steht für jede Kombination der Zeilen an derselben Stelle.
    @Test("Knopfreihe gleich für alle 16 Kombinationen der Zeilen")
    func buttonRowStaysPutForEveryCombination() {
        let reference = Self.metrics()
        for rows in Self.allRows {
            let metrics = Self.metrics(rows: rows)
            #expect(metrics.buttonRowBottomInset == reference.buttonRowBottomInset, "\(rows)")
            #expect(metrics.bottomInset == 64)
            #expect(metrics.textTop == reference.textTop)
            #expect(metrics.textBlockHeight == reference.textBlockHeight)
            // Die Zeilen darüber füllen höchstens den Block; die Knopfreihe verlässt die Bühne nie.
            #expect(metrics.contentHeight <= metrics.textBlockHeight - metrics.bottomInset)
            #expect(metrics.stageHeight - metrics.bottomInset >= metrics.stageHeight - metrics.textBlockHeight)
        }
    }

    @Test("Jede entfallende Zeile macht den Block kleiner, nie größer")
    func removingARowShrinksTheBlock() {
        let all = TVDetailStageMetrics.contentHeight(rows: .all)
        for rows in Self.allRows {
            #expect(TVDetailStageMetrics.contentHeight(rows: rows) <= all)
        }
        #expect(TVDetailStageMetrics.contentHeight(rows: .init(meta: false, ratings: false, description: false))
            == TVDetailStageMetrics.titleGroupHeight + TVHomeStageMetrics.descriptionToButtons
                + TVHomeStageMetrics.buttonRowHeight)
    }

    @Test("Die Bühnenhöhe hängt weder an den Zeilen noch am Aufbau")
    func stageHeightIsIndependentOfContent() {
        for arrangement in [TVDetailStageMetrics.Arrangement.scene, .poster] {
            let heights = Self.allRows.map { Self.metrics(arrangement, rows: $0).stageHeight }
            #expect(Set(heights) == [1_080])
        }
    }

    // MARK: Plakat

    @Test("Plakat 584 × 876, von 140 bis 64 über dem Fuß, 2:3")
    func posterSize() {
        let metrics = Self.metrics(.poster)
        #expect(metrics.posterSize == CGSize(width: 584, height: 876))
        #expect(metrics.posterTop == 140)
        #expect(metrics.posterTop + metrics.posterSize.height == 1_080 - metrics.bottomInset)
        #expect(metrics.posterTrailing == 80)
    }

    @Test("Eine sehr niedrige Bühne macht Plakat und Text-Oberkante nie negativ")
    func lowStage() {
        for height in [CGFloat(720), 100, 0] {
            let metrics = Self.metrics(.poster, screen: CGSize(width: 1_920, height: height))
            #expect(metrics.posterSize.height >= 0)
            #expect(metrics.posterSize.width >= 0)
            #expect(metrics.textTop >= 0)
        }
    }

    @Test("Kleines Plakat: 300 px Quellbreite ergeben 300 × 450 pt bei Skala 2")
    func smallPosterSize() {
        let metrics = Self.metrics(.poster)
        let size = DetailStageMetrics.smallPosterSize(
            fitted: metrics.posterSize, sourcePixelSize: CGSize(width: 300, height: 450), displayScale: 2
        )
        #expect(abs(size.width - 300) < 1e-9)
        #expect(abs(size.height - 450) < 1e-9)
    }

    // MARK: Auslauf

    @Test("Deckung an der Text-Oberkante: 76 % dunkel, 85 % hell, 90 % mit „Kontrast erhöhen“ — für jede Kombination")
    func coverageAtTheTextTopForEveryCombination() {
        struct Case { let scheme: ColorScheme; let increased: Bool; let minimum: Double }
        let cases = [
            Case(scheme: .dark, increased: false, minimum: 0.76), Case(scheme: .light, increased: false, minimum: 0.85),
            Case(scheme: .dark, increased: true, minimum: 0.90), Case(scheme: .light, increased: true, minimum: 0.90)
        ]
        for arrangement in [TVDetailStageMetrics.Arrangement.scene, .poster] {
            for rows in Self.allRows {
                let metrics = Self.metrics(arrangement, rows: rows)
                let textTop = metrics.textTop / metrics.stageHeight
                for item in cases {
                    let fade = metrics.fade(scheme: item.scheme, increasedContrast: item.increased)
                    #expect(abs(fade.coverage(at: textTop) - item.minimum) < 1e-9, "\(item) \(rows)")
                    #expect(fade.coverage(at: 1) == 1)
                }
            }
        }
    }

    @Test("Der Auslauf ist in beiden Aufbauten und für jede Kombination derselbe")
    func fadeIsTheSameEverywhere() {
        let reference = Self.metrics().fade(scheme: .light, increasedContrast: false)
        for arrangement in [TVDetailStageMetrics.Arrangement.scene, .poster] {
            for rows in Self.allRows {
                #expect(Self.metrics(arrangement, rows: rows).fade(scheme: .light, increasedContrast: false) == reference)
            }
        }
    }

    @Test("Die Deckung wächst im ganzen Block nie rückwärts, die Knopfreihe eingeschlossen")
    func coverageNeverDropsInsideTheBlock() {
        let metrics = Self.metrics()
        let fade = metrics.fade(scheme: .dark, increasedContrast: false)
        let textTop = metrics.textTop / metrics.stageHeight
        var previous = fade.coverage(at: textTop)
        for step in 0...100 {
            let location = textTop + (1 - textTop) * CGFloat(step) / 100
            let value = fade.coverage(at: location)
            #expect(value >= previous - 1e-12)
            previous = value
        }
    }

    // MARK: Bildwahl

    @Test("Szenenbild füllt die Bühne; sonst Plakat scharf in Plakatgröße (w780); sonst kein Bild")
    func sceneFallbackChain() throws {
        let metrics = Self.metrics(.scene)
        let fill = try #require(metrics.imageRequest(scene: "https://x/b.jpg", poster: "https://x/p.jpg"))
        #expect(fill.urlString == "https://x/b.jpg")
        #expect(fill.fillsTarget)
        #expect(!fill.isPoster)
        #expect(fill.size == CGSize(width: 1_920, height: 1_080))
        let fitted = try #require(metrics.imageRequest(scene: nil, poster: "https://x/p.jpg"))
        #expect(fitted.urlString == "https://x/p.jpg")
        #expect(!fitted.fillsTarget)
        #expect(fitted.isPoster)
        #expect(fitted.size == metrics.posterSize)
        #expect(metrics.imageRequest(scene: nil, poster: nil) == nil)
        #expect(metrics.imageRequest(scene: "", poster: "  ") == nil)
    }

    @Test("Der Plakat-Aufbau bestellt nie ein Szenenbild")
    func posterArrangementNeverUsesAScene() throws {
        let metrics = Self.metrics(.poster)
        let request = try #require(metrics.imageRequest(scene: "https://x/b.jpg", poster: "https://x/p.jpg"))
        #expect(request.urlString == "https://x/p.jpg")
        #expect(request.size == metrics.posterSize)
        #expect(metrics.imageRequest(scene: "https://x/b.jpg", poster: nil) == nil)
    }

    @Test("Detailplakat lädt w780; scheitert diese Variante, gilt das Original und es wird nichts gemeldet")
    func largePosterAndFallback() throws {
        let original = "https://image.tmdb.org/t/p/w500/abc.jpg"
        let metrics = Self.metrics(.poster)
        let large = try #require(metrics.imageRequest(scene: nil, poster: original))
        #expect(large.urlString == "https://image.tmdb.org/t/p/w780/abc.jpg")
        #expect(large.failureAction == .retryWithOriginal(original))
        let fallback = try #require(metrics.imageRequest(scene: nil, poster: original, enlargedFailed: [original]))
        #expect(fallback.urlString == original)
        #expect(fallback.failureAction == .report(original))
        // Fremde Adressen bleiben unberührt.
        let foreign = try #require(metrics.imageRequest(scene: nil, poster: "https://x/p.jpg"))
        #expect(foreign.urlString == "https://x/p.jpg")
    }

    @Test("Aufbau aus dem Rohwert der Darstellung")
    func arrangementFromRawValue() {
        #expect(TVDetailStageMetrics.arrangement(presentationRaw: ArtworkPresentationStyle.poster.rawValue) == .poster)
        #expect(TVDetailStageMetrics.arrangement(presentationRaw: ArtworkPresentationStyle.backdrop.rawValue) == .scene)
    }

    // MARK: Folgenzeile (R6b), Konstanten

    @Test("Folgen-Standbild 260 × 146,25; die Beschreibung hat feste zwei Zeilen (B-957)")
    func episodeArtwork() {
        let size = TVDetailStageMetrics.episodeArtworkSize
        #expect(size.width == 260)
        #expect(size.height == 146.25)
        #expect(TVDetailStageMetrics.episodeDescriptionLines == 2)
        // 36 Titel + 32 Meta + 2 × 36 Beschreibung + 16 Luft = 156 über dem Standbild, plus 2 × 16 Innenabstand.
        #expect(TVDetailStageMetrics.episodeRowWithDescriptionMaxHeight == 188)
        #expect(TVDetailStageMetrics.episodeRowWithDescriptionMaxHeight >= TVDetailStageMetrics.episodeRowHeight)
    }

    @Test("Restmaß der entfallenen Kopfrechnung: Pfeil-Fußabstand 30 (auch die Start-Bühne)")
    func remainingHeaderConstants() {
        #expect(DetailHeaderLayout.tvCaptionBottomInset == 30)
    }

    @Test("Alle Abstände und Höhen liegen auf der Apple-TV-Skala, mindestens 8")
    func constantsAreOnTheScale() {
        let spacings: [CGFloat] = [
            TVDetailStageMetrics.ratingGap, TVDetailStageMetrics.progressBarHeight,
            TVDetailStageMetrics.descriptionToProgress, TVDetailStageMetrics.progressToButtons,
            TVDetailStageMetrics.posterGap, TVDetailStageMetrics.episodeRowInset, TVDetailStageMetrics.episodeContentGap,
            TVDetailStageMetrics.episodeRowSpacing, TVDetailStageMetrics.episodeStatusBox, TVDetailStageMetrics.seasonChipGap
        ]
        for value in spacings {
            #expect(value >= 8)
            #expect(Spacing.tvScale.contains(value) || value == Spacing.progressBarTV, "\(value)")
        }
        #expect(TVDetailStageMetrics.episodeRadius == 16)
        #expect(TVDetailStageMetrics.descriptionLineLimit == 2)
        #expect(TVDetailStageMetrics.ratingRowHeight == 56)
        #expect(TVDetailStageMetrics.descriptionLineHeight == 36)
    }
}

/// Geteilte Bausteine, die R6a für den Apple TV öffnet: Staffelfeld der Meta-Zeile und die Reservierung
/// der Beschreibung. iPhone und iPad bleiben unverändert (ohne Staffelfeld).
@Suite("Meta-Zeile und Reservierung für den Apple TV (B-898 R6a)")
struct DetailHeadForTVTests {
    @Test("Das Staffelfeld steht nach dem Jahr, vor der Laufzeit, und ist eine Angabe der Zeile")
    func seasonsSegmentOrder() {
        let content = DetailMetaRow.Content(
            year: 2024, runtimeMinutes: 45, ageRating: "12", genre: "Drama", seasonsText: "2 Staffeln"
        )
        #expect(content.hasAny)
        #expect(DetailMetaRow.segments(for: content).map(\.id) == ["year", "seasons", "runtime", "age", "genre"])
        #expect(DetailMetaRow.Content(seasonsText: "1 Staffel").hasAny)
        #expect(!DetailMetaRow.Content(seasonsText: "").hasAny)
    }

    @Test("Ohne Staffelfeld bleibt die Zeile wie auf iPhone und iPad")
    func withoutSeasonsNothingChanges() {
        let content = DetailMetaRow.Content(year: 2024, runtimeMinutes: 118, ageRating: "12", genre: "Drama")
        #expect(DetailMetaRow.segments(for: content).map(\.id) == ["year", "runtime", "age", "genre"])
    }

    @Test("Das Staffelfeld entfällt nie, wenn die Breite nicht reicht")
    func seasonsNeverDrops() {
        let content = DetailMetaRow.Content(
            year: 2024, runtimeMinutes: 45, ageRating: "12", genre: "Drama", seasonsText: "2 Staffeln"
        )
        let segments = DetailMetaRow.segments(for: content)
        for count in 0...3 {
            let ids = DetailMetaRow.visible(segments, dropping: count, dropsGenre: false).map(\.id)
            #expect(ids.contains("seasons"))
            #expect(ids.contains("age"))
        }
    }

    @Test("Die Beschreibung hält ihren Platz, solange ein Ladeversuch läuft; danach nur mit Text")
    func descriptionReservationFollowsTheAttempt() {
        var reservation = DetailHeadReservation()
        let attempt = reservation.begin(owner: "film-1")
        #expect(reservation.reservesDescription(hasDescription: false))
        reservation.settle(attempt)
        #expect(!reservation.reservesDescription(hasDescription: false))
        #expect(reservation.reservesDescription(hasDescription: true))
    }
}

/// Die Wertung steht in der Sprache des Geräts: Der Anbieterwert kommt mit Punkt („7.4“), Deutsch zeigt
/// „7,4“ (Befund der Sichtprüfung R6a).
@Suite("Wertung: Dezimaltrennzeichen nach Sprache (B-898 R6a)")
struct DetailRatingDisplayTests {
    @Test("Deutsch zeigt das Komma, Englisch den Punkt")
    func decimalSeparatorFollowsTheLocale() {
        let rating = DetailRating(id: "r", value: "7.4")
        #expect(rating.displayValue(locale: Locale(identifier: "de_DE")) == "7,4")
        #expect(rating.displayValue(locale: Locale(identifier: "en_US")) == "7.4")
    }

    @Test("Eine Nachkommastelle bleibt erhalten, Unlesbares bleibt unverändert")
    func keepsOneFractionDigitAndLeavesUnparsableTextAlone() {
        #expect(DetailRating(id: "r", value: "8.0").displayValue(locale: Locale(identifier: "de_DE")) == "8,0")
        #expect(DetailRating(id: "r", value: "87 %").displayValue(locale: Locale(identifier: "de_DE")) == "87 %")
    }
}

/// Fremdwertungen auf dem Apple TV (B-909 PR 5): Fertig formatierte Werte bleiben unverändert, und die Reihe
/// bricht auf höchstens zwei Zeilen um.
@Suite("Wertungsreihe auf dem Apple TV: Werte und Umbruch (B-909 PR 5)")
struct TVRatingRowTests {
    private let de = Locale(identifier: "de_DE")

    @Test("Eine Kapsel mit Logo behält ihren fertig formatierten Wert — auch „74“ wird nie „74,0“")
    func logoChipsKeepTheirFormattedValue() {
        for value in ["74", "93 %", "7,8 · 1,2 Mio.", "3,8", "7,6"] {
            #expect(DetailRating(id: "x", value: value, source: "X", logo: "RatingLogoX").displayValue(locale: de) == value)
        }
    }

    @Test("Ohne Logo gilt wie bisher die Schreibweise der Gerätesprache")
    func starChipFollowsTheLocale() {
        #expect(DetailRating(id: "rating", value: "7.6").displayValue(locale: de) == "7,6")
        #expect(DetailRating(id: "rating", value: "7.6", source: "TMDB").displayValue(locale: de) == "7,6")
    }

    private struct FadeCase { let scheme: ColorScheme; let increased: Bool; let minimum: Double }

    @Test("Der größte tatsächliche Block hat zwei Wertungszeilen; seine Oberkante erreicht die Deckung 76/85/90 %")
    func coverageHoldsAtTheTopOfTheTwoLineBlock() {
        let metrics = TVDetailStageMetrics(
            arrangement: .scene, screen: CGSize(width: 1_920, height: 1_080), safeTop: 60, safeBottom: 60, contentLeading: 80
        )
        let twoLineBlock = TVDetailStageMetrics.contentHeight(rows: .all)
            + (TVDetailStageMetrics.ratingRowHeight(lines: 2) - TVDetailStageMetrics.ratingRowHeight) + metrics.bottomInset
        #expect(metrics.textBlockHeight == twoLineBlock)
        let top = (metrics.stageHeight - twoLineBlock) / metrics.stageHeight
        let cases = [
            FadeCase(scheme: .dark, increased: false, minimum: 0.76), FadeCase(scheme: .light, increased: false, minimum: 0.85),
            FadeCase(scheme: .dark, increased: true, minimum: 0.90), FadeCase(scheme: .light, increased: true, minimum: 0.90)
        ]
        for item in cases {
            let fade = metrics.fade(scheme: item.scheme, increasedContrast: item.increased)
            #expect(fade.coverage(at: top) >= item.minimum - 1e-9, "\(item.scheme) \(item.increased)")
        }
        // Der Ein-Zeilen-Block liegt tiefer und ist damit erst recht gedeckt.
        let oneLineTop = (metrics.stageHeight - TVDetailStageMetrics.contentHeight(rows: .all) - metrics.bottomInset)
            / metrics.stageHeight
        #expect(metrics.fade(scheme: .dark, increasedContrast: false).coverage(at: oneLineTop) >= 0.76)
    }

    @Test("Zeilenhöhe: eine Zeile 56, zwei Zeilen 56 + 16 + 56, nie mehr als zwei")
    func rowHeightGrowsByOneLine() {
        #expect(TVDetailStageMetrics.ratingRowHeight(lines: 1) == TVDetailStageMetrics.ratingRowHeight)
        #expect(TVDetailStageMetrics.ratingRowHeight(lines: 2) == 128)
        #expect(TVDetailStageMetrics.ratingRowHeight(lines: 0) == 56)
        #expect(TVDetailStageMetrics.ratingRowHeight(lines: 9) == 128)
    }

    @Test("Passt alles in die Breite, bleibt es eine Zeile")
    func singleLine() {
        let widths: [CGFloat] = [300, 200, 150, 150]
        #expect(RatingRowPacking.rows(widths: widths, available: 1_136, spacing: 16) == [0, 0, 0, 0])
        #expect(RatingRowPacking.lineCount(widths: widths, available: 1_136, spacing: 16) == 1)
    }

    @Test("Die Grenze zählt mit dem Abstand: genau passend bleibt in der Zeile, ein Punkt mehr bricht um")
    func boundary() {
        #expect(RatingRowPacking.rows(widths: [100, 100], available: 216, spacing: 16) == [0, 0])
        #expect(RatingRowPacking.rows(widths: [100, 100], available: 215.5, spacing: 16) == [0, 1])
    }

    @Test("Zu wenig Breite bricht auf die zweite Zeile um")
    func wrapsToSecondLine() {
        let widths: [CGFloat] = [400, 300, 300, 300]
        #expect(RatingRowPacking.rows(widths: widths, available: 1_000, spacing: 16) == [0, 0, 1, 1])
        #expect(RatingRowPacking.fits(widths: widths, available: 1_000, spacing: 16))
    }

    @Test("Was auch in zwei Zeilen nicht passt, passt nicht — die Ansicht nimmt dann ein kürzeres Präfix")
    func overflowNeedsAShorterPrefix() {
        let widths: [CGFloat] = [500, 500, 500, 500]
        #expect(!RatingRowPacking.fits(widths: widths, available: 1_000, spacing: 16))
        #expect(!RatingRowPacking.fits(widths: Array(widths.prefix(3)), available: 1_000, spacing: 16))
        #expect(RatingRowPacking.fits(widths: Array(widths.prefix(2)), available: 1_000, spacing: 16))
        #expect(RatingRowPacking.fits(widths: widths, available: 1_020, spacing: 16))
    }

    @Test("Eine zu breite erste Kapsel wird auf die Zeilenbreite gekürzt, nichts überläuft")
    func oversizedFirstChipIsClamped() {
        let sizes = [CGSize(width: 900, height: 56), CGSize(width: 100, height: 56)]
        let result = RatingRowPacking.frames(sizes: sizes, available: 500, spacing: 16, lineSpacing: 16)
        #expect(result.frames[0] == CGRect(x: 0, y: 0, width: 500, height: 56))
        #expect(result.frames[1] == CGRect(x: 0, y: 72, width: 100, height: 56))
        #expect(result.frames.allSatisfy { $0.minX >= 0 && $0.maxX <= 500 })
        #expect(result.size == CGSize(width: 500, height: 128))
        let single = RatingRowPacking.frames(sizes: [sizes[0]], available: 500, spacing: 16, lineSpacing: 16)
        #expect(single.size == CGSize(width: 500, height: 56), "die letzte Fassung der Ansicht bleibt in der Breite")
    }

    @Test("Rahmen: zweite Zeile liegt um Kapselhöhe plus Zeilenabstand tiefer, leer ist leer")
    func framesOfTwoLines() {
        let sizes = [CGSize(width: 400, height: 56), CGSize(width: 300, height: 56), CGSize(width: 300, height: 56)]
        let result = RatingRowPacking.frames(sizes: sizes, available: 1_000, spacing: 16, lineSpacing: 16)
        #expect(result.frames.map(\.minY) == [0, 0, 72])
        #expect(result.frames.map(\.minX) == [0, 416, 0])
        #expect(result.size == CGSize(width: 716, height: 128))
        #expect(RatingRowPacking.frames(sizes: [], available: 100, spacing: 16, lineSpacing: 16).size == .zero)
    }

    @Test("Eine zu breite Kapsel bekommt ihre eigene Zeile; leer bleibt leer")
    func oversizedAndEmpty() {
        #expect(RatingRowPacking.rows(widths: [900, 100], available: 500, spacing: 16) == [0, 1])
        #expect(RatingRowPacking.lineCount(widths: [], available: 500, spacing: 16) == 0)
        #expect(RatingRowPacking.fits(widths: [], available: 500, spacing: 16))
    }
}

@Suite("TVDetailStageMetrics — Kinobühne: Schatten hinter dem Text")
struct TVDetailStageScrimTests {
    private func metrics(_ rows: TVDetailStageMetrics.Rows) -> TVDetailStageMetrics {
        TVDetailStageMetrics(
            arrangement: .scene, screen: CGSize(width: 1_920, height: 1_080), safeTop: 60, safeBottom: 60, contentLeading: 80, rows: rows
        )
    }

    /// Der Schatten liegt hinter allen Zeilen samt Knopfreihe, läuft rechts neben dem Text aus und hängt nie an den Zeilen.
    @Test func theShadowCoversTheWholeBlockLeavesTheRightFreeAndNeverDependsOnTheRows() throws {
        let full = metrics(.all), bare = metrics(TVDetailStageMetrics.Rows(meta: false, ratings: false, description: false))
        #expect(full.sceneScrim == bare.sceneScrim, "sonst würde beim Entfallen einer Zeile neu gemessen")
        let scrim = full.sceneScrim
        #expect(scrim.textFrame.maxY == full.stageHeight - full.bottomInset)
        #expect(scrim.textFrame.height == full.contentHeight)
        #expect(scrim.fadesSideways)
        #expect(try #require(scrim.sideStops.last).opacity == 0)
    }

    @Test func theTextIsReadableOnAWhiteImage() {
        let scrim = metrics(.all).sceneScrim
        let fade = scrim.fade(coverage: StageSceneScrim.coverage(for: [[1, 1, 1]], increasedContrast: false))
        for y in stride(from: scrim.textFrame.minY, through: scrim.textFrame.maxY, by: 8) {
            #expect(StageSceneScrim.contrast(onPixel: [1, 1, 1], coverage: fade.coverage(at: y / scrim.area.height)) >= 4.5)
        }
    }
}
