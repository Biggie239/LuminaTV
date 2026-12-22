import IPTVModels
import Testing
@testable import IPTVSync

@Suite struct EpisodeDisplayTitleTests {
    @Test func composePrefixesSeriesWhenEpisodeTitleIsDistinct() {
        #expect(
            EpisodeDisplayTitle.compose(seriesTitle: "Northern Lights", episodeTitle: "Ankunft")
            == "Northern Lights — Ankunft"
        )
    }

    @Test func composeSkipsSeriesPrefixWhenEpisodeTitleAlreadyLeadsWithSeriesName() {
        #expect(
            EpisodeDisplayTitle.compose(
                seriesTitle: "The Last of Us",
                episodeTitle: "The Last of Us - S01E02 - Infiziert"
            ) == "The Last of Us - S01E02 - Infiziert"
        )
        #expect(
            EpisodeDisplayTitle.compose(
                seriesTitle: "1883",
                episodeTitle: "1883 - S01E01 - Episode 1"
            ) == "1883 - S01E01 - Episode 1"
        )
        #expect(
            EpisodeDisplayTitle.compose(
                seriesTitle: "Aus Mangel an Beweisen",
                episodeTitle: "Aus Mangel an Beweisen - S01E08 - Das Urteil"
            ) == "Aus Mangel an Beweisen - S01E08 - Das Urteil"
        )
    }

    @Test func composeIsCaseInsensitiveForLeadingSeriesMatch() {
        #expect(
            EpisodeDisplayTitle.compose(
                seriesTitle: "Breaking Bad",
                episodeTitle: "breaking bad - S01E01 - Pilot"
            ) == "breaking bad - S01E01 - Pilot"
        )
    }

    /// iPad-Befund 2026-11-06: Die Kürzung hinter dem Klammer-Jahr nahm Download-Zeilen von
    /// Folgen den Folgenteil — jede Zeile einer Serie hieß nur „Lanterns (2026)".
    @Test func downloadRowTitleKeepsTheEpisodePartBehindAYearInTheSeriesName() {
        #expect(
            EpisodeDisplayTitle.downloadRowTitle(
                storedDisplayTitle: "Lanterns (2026) — Folge 3", seriesTitle: "Lanterns (2026)"
            ) == "Lanterns (2026) — Folge 3"
        )
        #expect(
            EpisodeDisplayTitle.downloadRowTitle(
                storedDisplayTitle: "DE | Lanterns (2026) — Folge 3", seriesTitle: "DE | Lanterns (2026)"
            ) == "Lanterns (2026) — Folge 3"
        )
        #expect(
            EpisodeDisplayTitle.downloadRowTitle(
                storedDisplayTitle: "Lanterns (2026) - S01E02 - Funken", seriesTitle: "Lanterns (2026)"
            ) == "Lanterns (2026) - S01E02 - Funken"
        )
    }

    struct CardTitle: Sendable {
        let stored: String
        let series: String?
        let expected: String
    }

    /// B-996: „Weiterschauen“ zeigte „Lanterns (2026) (US) - S01E05 - …“.
    @Test(arguments: [
        CardTitle(stored: "Lanterns (2026) (US) - S01E05 - Kapitel 5", series: "Lanterns (2026) (US)", expected: "Lanterns - S01E05 - Kapitel 5"),
        CardTitle(stored: "Lanterns (2026) (US) - S01E05 - Kapitel 5", series: nil, expected: "Lanterns - S01E05 - Kapitel 5"),
        CardTitle(stored: "Lanterns (2026) (US) — Folge 3", series: "Lanterns (2026) (US)", expected: "Lanterns — Folge 3"),
        CardTitle(stored: "Lanterns (2026) - Folge 3", series: "Lanterns (2026)", expected: "Lanterns - Folge 3"),
        CardTitle(stored: "LANTERNS (2026): Folge 3", series: "Lanterns (2026)", expected: "LANTERNS: Folge 3"),
        CardTitle(stored: "Lanterns (2026)", series: "Lanterns (2026)", expected: "Lanterns"),
        CardTitle(stored: "Lanterns (2026) Folge 3", series: "Lanterns (2026)", expected: "Lanterns Folge 3"),
        CardTitle(stored: "Lanterns (2026) — Lanterns (2026) Folge 3", series: "Lanterns (2026)", expected: "Lanterns Folge 3"),
        CardTitle(stored: "Dark — Dark Folge 3", series: "Dark", expected: "Dark — Dark Folge 3"),
        CardTitle(stored: "Dark — Dark Matters", series: "Dark", expected: "Dark — Dark Matters"),
        CardTitle(stored: "Dark — Dark 2.0", series: "Dark", expected: "Dark — Dark 2.0"),
        CardTitle(stored: "Dark — Dark Teil 2,0", series: "Dark", expected: "Dark — Dark Teil 2,0"),
        CardTitle(stored: "Dark — Dark Part 2-3", series: "Dark", expected: "Dark — Dark Part 2-3"),
        CardTitle(
            stored: "Lanterns (2026) — DE | Lanterns (2026) - S01E05 - Kapitel", series: "Lanterns (2026)",
            expected: "Lanterns - S01E05 - Kapitel"
        ),
        CardTitle(stored: "DE | Lanterns — Lanterns (2026) (US) S01E05", series: "DE | Lanterns", expected: "Lanterns S01E05"),
        CardTitle(stored: "Lanterns (2026) — SD/CAM - Lanterns (2026) Folge 3", series: "Lanterns (2026)", expected: "Lanterns Folge 3"),
        CardTitle(stored: "Dark — DE | Dark - Folge 3", series: "Dark", expected: "Dark - Folge 3"),
        CardTitle(stored: "Dark — DE | Dark Matters - S01E05", series: "Dark", expected: "Dark — DE | Dark Matters - S01E05"),
        CardTitle(stored: "Darkness", series: "Dark", expected: "Dark — Darkness"),
        CardTitle(stored: "Der Anruf (KI)", series: nil, expected: "Der Anruf (KI)"),
        CardTitle(stored: "SD/CAM - DE | Lanterns (2026) Folge 3", series: nil, expected: "Lanterns (2026) Folge 3"),
        CardTitle(stored: "DE - SD/CAM - Pilot", series: nil, expected: "Pilot"),
        CardTitle(stored: "Lanterns (2026) - S01E05", series: "Lanterns", expected: "Lanterns - S01E05"),
        CardTitle(stored: "Lanterns (2026) Folge 3", series: nil, expected: "Lanterns (2026) Folge 3"),
        CardTitle(stored: "DE | Pilot", series: nil, expected: "Pilot"),
        CardTitle(stored: "Folge 3 (DE)", series: "DE | Lanterns (2026)", expected: "Lanterns — Folge 3 (DE)"),
        CardTitle(stored: "DE - Lanterns (2026-2028) S01 E05", series: nil, expected: "Lanterns S01 E05"),
        CardTitle(stored: "SD/CAM - Lanterns (2026) | S01E05", series: nil, expected: "Lanterns | S01E05"),
        CardTitle(stored: "THIS IS US - S01E02 - Pilot", series: "THIS IS US", expected: "THIS IS US - S01E02 - Pilot"),
        CardTitle(stored: "1883 - S01E01 - Episode 1", series: "1883", expected: "1883 - S01E01 - Episode 1"),
        CardTitle(stored: "(2026) - S01E01", series: nil, expected: "(2026) - S01E01"),
        CardTitle(stored: "S01E05 - Pilot", series: nil, expected: "S01E05 - Pilot"),
        CardTitle(stored: "Pilot", series: nil, expected: "Pilot"),
    ])
    func continueCardTitleShortensOnlyTheSeriesName(card: CardTitle) {
        #expect(EpisodeDisplayTitle.continueCardTitle(storedDisplayTitle: card.stored, seriesTitle: card.series) == card.expected)
    }

    @Test func downloadRowTitleShortensMoviesAsBefore() {
        #expect(
            EpisodeDisplayTitle.downloadRowTitle(
                storedDisplayTitle: "DE | Bad Apples (2026)", seriesTitle: nil
            ) == TitleSanitizer.displayTitle("DE | Bad Apples (2026)")
        )
    }

    @Test func displayRepairsLegacyDuplicateSnapshots() {
        #expect(
            EpisodeDisplayTitle.display(
                storedDisplayTitle: "The Last of Us — The Last of Us - S01E02 - Infiziert",
                seriesTitle: "The Last of Us"
            ) == "The Last of Us - S01E02 - Infiziert"
        )
        #expect(
            EpisodeDisplayTitle.display(
                storedDisplayTitle: "Northern Lights — Ankunft",
                seriesTitle: "Northern Lights"
            ) == "Northern Lights — Ankunft"
        )
    }

    @Test func displaySplitsOnlyAfterFullSeriesPrefixWhenSeriesNameContainsSeparator() {
        #expect(
            EpisodeDisplayTitle.display(
                storedDisplayTitle: "Law & Order — SVU — Pilot",
                seriesTitle: "Law & Order — SVU"
            ) == "Law & Order — SVU — Pilot"
        )
        #expect(
            EpisodeDisplayTitle.display(
                storedDisplayTitle: "Law & Order — SVU — Law & Order — SVU — Pilot",
                seriesTitle: "Law & Order — SVU"
            ) == "Law & Order — SVU — Pilot"
        )
    }

    @Test func composeDoesNotStripSeriesWhenEpisodeTitleOnlySharesPrefix() {
        #expect(
            EpisodeDisplayTitle.compose(seriesTitle: "A", episodeTitle: "A New Beginning")
            == "A — A New Beginning"
        )
        #expect(
            EpisodeDisplayTitle.compose(seriesTitle: "X", episodeTitle: "X Marks the Spot")
            == "X — X Marks the Spot"
        )
    }

    @Test func composeFallsBackWhenEpisodeTitleEmpty() {
        #expect(EpisodeDisplayTitle.compose(seriesTitle: "Northern Lights", episodeTitle: "") == "Northern Lights")
        #expect(EpisodeDisplayTitle.compose(seriesTitle: "", episodeTitle: "Ankunft") == "Ankunft")
    }
}
