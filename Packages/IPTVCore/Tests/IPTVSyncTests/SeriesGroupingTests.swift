import Testing
import Foundation
@testable import IPTVSync

/// B-425: Zerlegung von M3U-Episoden-Namen in Serien-Schlüssel, Anzeige-Titel und
/// Staffel-/Folgen-Nummer — Grundlage der Import-Zeit-Gruppierung.
@Suite struct SeriesGroupingTests {
    @Test func standardMarkerSplitsTitleSeasonEpisode() {
        let result = SeriesGrouping.derive(name: "Breaking Bad S01E02")
        #expect(result.seriesKey == "breaking bad")
        #expect(result.displayTitle == "Breaking Bad")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 2)
    }

    @Test func shortFormLowercaseMarker() {
        let result = SeriesGrouping.derive(name: "dark s1e9")
        #expect(result.seriesKey == "dark")
        #expect(result.displayTitle == "dark")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 9)
    }

    @Test func trailingEpisodeTitleAfterMarkerIsDropped() {
        let result = SeriesGrouping.derive(name: "Breaking Bad S02E07 - Black and Blue")
        #expect(result.seriesKey == "breaking bad")
        #expect(result.displayTitle == "Breaking Bad")
        #expect(result.seasonNumber == 2)
        #expect(result.episodeNumber == 7)
    }

    @Test func separatorNoiseBeforeMarkerIsTrimmed() {
        // Typische Playlist-Schreibweisen: Trenner zwischen Titel und Marker.
        let result = SeriesGrouping.derive(name: "The Wire - S03E11")
        #expect(result.seriesKey == "the wire")
        #expect(result.displayTitle == "The Wire")
        #expect(result.seasonNumber == 3)
        #expect(result.episodeNumber == 11)
    }

    @Test func noMarkerFallsBackToWholeNameWithoutNumbers() {
        // `.series`-klassifiziert ohne SxxExx (Pfad-/Gruppen-Signal): ganzer Name als Identität,
        // keine Staffel/Folge — Detailseite zeigt eine flache „Folgen"-Liste.
        let result = SeriesGrouping.derive(name: "Alpha Serie Kanal 000060")
        #expect(result.seriesKey == "alpha serie kanal 000060")
        #expect(result.displayTitle == "Alpha Serie Kanal 000060")
        #expect(result.seasonNumber == nil)
        #expect(result.episodeNumber == nil)
    }

    @Test func multipleWhitespaceAndCaseCollapseIntoOneKey() {
        // Beide Schreibweisen derselben Serie müssen auf DENSELBEN Schlüssel fallen.
        let first = SeriesGrouping.derive(name: "  Breaking   BAD  S01E01")
        let second = SeriesGrouping.derive(name: "breaking bad S01E03")
        #expect(first.seriesKey == second.seriesKey)
        #expect(first.displayTitle == "Breaking BAD")
    }

    @Test func markerOnlyNameKeepsMarkerAsTitle() {
        // Pathologisch: nichts vor dem Marker — der Name selbst bleibt Identität/Anzeige,
        // statt eines leeren Schlüssels (leerer Key würde alle solchen Einträge vermengen).
        let result = SeriesGrouping.derive(name: "S01E01")
        #expect(result.seriesKey == "s01e01")
        #expect(result.displayTitle == "S01E01")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 1)
    }

    @Test func emptyNameYieldsEmptyKeyAndNoNumbers() {
        let result = SeriesGrouping.derive(name: "")
        #expect(result.seriesKey.isEmpty)
        #expect(result.displayTitle.isEmpty)
        #expect(result.seasonNumber == nil)
        #expect(result.episodeNumber == nil)
    }

    @Test func threeDigitEpisodeNumberParses() {
        let result = SeriesGrouping.derive(name: "One Piece S01E123")
        #expect(result.seriesKey == "one piece")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 123)
    }

    @Test func firstMarkerWinsWhenMultiplePresent() {
        // Mehrfach-Marker (Re-Uploads o. ä.): der ERSTE Marker trennt Titel und Episode —
        // deterministisch, gleiche Serie bleibt gleicher Schlüssel.
        let result = SeriesGrouping.derive(name: "Show S01E02 S01E03")
        #expect(result.seriesKey == "show")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 2)
    }

    // MARK: - B-503: Marker mit Leerzeichen/Trennern zwischen Staffel und Folge

    @Test func spacedMarkerSplitsTitleSeasonEpisode() {
        // Der belegte Gerätefall (122k Episoden): Quelle schreibt `S01 E01` mit Leerzeichen.
        let result = SeriesGrouping.derive(name: "The Walking Dead S01 E01")
        #expect(result.seriesKey == "the walking dead")
        #expect(result.displayTitle == "The Walking Dead")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 1)
    }

    @Test func spacedAndJoinedFormsOfSameSeriesShareOneKey() {
        // Kernanforderung: `S01 E01` und `S01E02` derselben Serie → EIN Serienschlüssel.
        let spaced = SeriesGrouping.derive(name: "The Walking Dead S01 E01")
        let joined = SeriesGrouping.derive(name: "The Walking Dead S01E02")
        #expect(spaced.seriesKey == joined.seriesKey)
    }

    @Test func commonSeparatorsBetweenSeasonAndEpisodeParse() {
        // Übliche Trenner laut Konzept: Punkt, Bindestrich, Unterstrich, „ - ".
        let dot = SeriesGrouping.derive(name: "Dark S01.E03")
        #expect(dot.seriesKey == "dark")
        #expect(dot.seasonNumber == 1)
        #expect(dot.episodeNumber == 3)

        let dash = SeriesGrouping.derive(name: "The Wire S02-E05")
        #expect(dash.seriesKey == "the wire")
        #expect(dash.seasonNumber == 2)
        #expect(dash.episodeNumber == 5)

        let underscore = SeriesGrouping.derive(name: "Show S01_E02")
        #expect(underscore.seriesKey == "show")
        #expect(underscore.seasonNumber == 1)
        #expect(underscore.episodeNumber == 2)

        let spacedDash = SeriesGrouping.derive(name: "True Detective S03 - E04")
        #expect(spacedDash.seriesKey == "true detective")
        #expect(spacedDash.seasonNumber == 3)
        #expect(spacedDash.episodeNumber == 4)
    }

    @Test func spacedShortFormLowercaseParses() {
        let result = SeriesGrouping.derive(name: "dark s1 e9")
        #expect(result.seriesKey == "dark")
        #expect(result.seasonNumber == 1)
        #expect(result.episodeNumber == 9)
    }

    @Test func seasonWithoutEpisodeNumberIsNotAMarker() {
        // Konservativ: die Erkennung bleibt an BEIDE Zahlen gebunden — „S05 Extra" oder
        // „S01 Ende" dürfen den Titel nicht abschneiden.
        let extra = SeriesGrouping.derive(name: "Show S05 Extra")
        #expect(extra.seriesKey == "show s05 extra")
        #expect(extra.seasonNumber == nil)

        let ende = SeriesGrouping.derive(name: "Show S01 Ende 2")
        #expect(ende.seriesKey == "show s01 ende 2")
        #expect(ende.seasonNumber == nil)
    }

    @Test func spaceAfterSeasonLetterIsNotAMarker() {
        // Trenner sind nur ZWISCHEN den beiden Zahlenblöcken erlaubt — „S 12 E 3" bleibt Titel
        // (kein Marker), damit normale Titelbestandteile nicht versehentlich zerlegt werden.
        let result = SeriesGrouping.derive(name: "Boeing 747 S 12 E 3")
        #expect(result.seriesKey == "boeing 747 s 12 e 3")
        #expect(result.seasonNumber == nil)
    }
}
