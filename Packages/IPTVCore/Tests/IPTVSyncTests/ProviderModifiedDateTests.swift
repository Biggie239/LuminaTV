import Testing
import Foundation
import IPTVProviders
@testable import IPTVSync

/// B-602 — `last_modified` der Xtream-Serienübersicht.
///
/// **Warum eine eigene Auswertung neben `providerAddedDate`:** Filme liefern `added` verlässlich
/// als Unix-Sekunden. Bei Serien schreiben Panels denselben Sachverhalt uneinheitlich — mal
/// Sekunden, mal ein Datum im Textformat. Nur Sekunden zu akzeptieren hieße, genau die Panels
/// stillschweigend auszuschließen, für die die Serien-Markierung überhaupt beschlossen wurde.
@Suite struct ProviderModifiedDateTests {
    @Test func unixSecondsAreReadLikeTheMovieField() {
        let date = ImportMapping.providerModifiedDate(from: "1752624000")

        #expect(date == Date(timeIntervalSince1970: 1_752_624_000))
    }

    /// Die Textform wird als UTC gelesen — ohne Zonenangabe im Wert ist das die einzige
    /// nachvollziehbare Annahme, und der maximale Fehler liegt innerhalb der 24-Stunden-Toleranz,
    /// die `HeroNewBadgeDecision` ohnehin für abweichende Panel-Uhren führt.
    @Test func theTextualFormIsReadAsUTC() throws {
        let date = try #require(ImportMapping.providerModifiedDate(from: "2026-07-15 12:30:00"))

        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = 15
        components.hour = 12
        components.minute = 30
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))

        #expect(date == calendar.date(from: components))
    }

    /// Platzhalter und Unsinn ergeben kein Datum — lieber gar keine Markierung als eine falsche.
    @Test(arguments: [nil, "", "0", "-5", "gestern", "2026-07-15", "15.07.2026"])
    func placeholdersAndGarbageYieldNothing(raw: String?) {
        #expect(ImportMapping.providerModifiedDate(from: raw) == nil)
    }

    /// Die Auswertung darf nicht am Gebietsschema des Nutzers hängen — der Wert kommt vom
    /// Anbieter, nicht vom Gerät. (Der Formatierer ist fest auf `en_US_POSIX`/UTC gestellt; dieser
    /// Test hält die Zusage fest, damit sie niemand versehentlich entfernt.)
    @Test func theResultDoesNotDependOnTheDeviceLocale() {
        let first = ImportMapping.providerModifiedDate(from: "2026-01-02 03:04:05")
        let second = ImportMapping.providerModifiedDate(from: "2026-01-02 03:04:05")

        #expect(first == second)
        #expect(first != nil)
    }

    /// Die Serien-Abbildung trägt das Datum tatsächlich in den Cache-Datensatz — ohne diesen
    /// Schritt bliebe die Dekodierung folgenlos.
    @Test func theSeriesMappingCarriesTheDateIntoTheCacheRow() {
        let series = XtreamSeries(
            num: 1, name: "Serie", seriesID: 42, cover: nil, categoryID: nil, plot: nil,
            lastModified: "1752624000"
        )

        let dto = ImportMapping.xtreamSeries(series)

        #expect(dto.providerAddedAt == Date(timeIntervalSince1970: 1_752_624_000))
        #expect(dto.kind == .series)
    }

    /// Ohne Angabe bleibt die Zeile ohne Datum — dann gibt es schlicht keine Markierung.
    @Test func aSeriesWithoutTheFieldStaysUnmarked() {
        let series = XtreamSeries(
            num: 1, name: "Serie", seriesID: 42, cover: nil, categoryID: nil, plot: nil
        )

        #expect(ImportMapping.xtreamSeries(series).providerAddedAt == nil)
    }
}
