import Foundation
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Nadelbildung des Abgleichs (B-780; seit B-902 PR 6 aus den TMDB-Wochenlisten): Primärname,
/// Originaltitel und Aliasse zählen gleichermaßen, dazu die Nummer des Eintrags für den exakten
/// Abgleich über die Anbieter-Kennung. Ohne Anreicherungs-Cache und ohne Netz.
@Suite("TrendingCatalogResolver Nadeln")
struct TrendingCatalogResolverAliasTests {
    private func makeEntry(
        title: String = "Avatar", year: Int? = 2009, aliases: [String] = [], original: String? = nil
    ) -> TrendingEntry {
        TrendingEntry(
            id: 42, title: title, originalTitle: original, posterPath: nil,
            backdropPath: nil, plot: nil, year: year, rating: nil, aliases: aliases
        )
    }

    @Test func primaernameUndAliasseSindNadeln() {
        let entry = makeEntry(aliases: ["Avatar: Aufbruch nach Pandora", "Avatar 1"])
        let movieEntry = TrendingCatalogResolver.buildMovieEntry(entry: entry)

        let titles = Set(movieEntry.needles.map(\.cleanedTitle))
        #expect(titles == ["avatar", "avatar: aufbruch nach pandora", "avatar 1"])
        #expect(movieEntry.expectedYear == 2009)
    }

    @Test func derFilmHatKeinenJahresRueckfallMehr() {
        // Der frühere Rückfall über den TMDB-Alias-Schlüssel entfiel mit PR 7 (B-822).
        #expect(TrendingCatalogResolver.buildMovieEntry(entry: makeEntry()).aliasYearFallback == nil)
    }

    @Test func einAngehaengtesJahrOderLandimNamenFaelltBeimBereinigenWeg() {
        let series = makeEntry(title: "Doctor Who (2005)", year: nil, aliases: ["The Office (US)"])
        let titles = Set(TrendingCatalogResolver.buildSeriesEntry(entry: series).needles.map(\.cleanedTitle))

        #expect(titles == ["doctor who", "the office"])
    }

    @Test func doppelteUndLeereNamenErgebenKeineDoppelteNadel() {
        let entry = makeEntry(title: "Dark", aliases: ["dark", "  ", "DARK"], original: "Dark")
        let seriesEntry = TrendingCatalogResolver.buildSeriesEntry(entry: entry)

        #expect(seriesEntry.needles.count == 1)
    }

    /// B-902 PR 6: Die Nummer der Liste ist die TMDB-Nummer und geht als Anbieter-Kennung in den Abgleich.
    @Test func dieNummerDesEintragsGehtAlsAnbieterKennungInDenAbgleich() {
        let entry = makeEntry()
        #expect(TrendingCatalogResolver.buildMovieEntry(entry: entry).providerTMDBID == 42)
        #expect(TrendingCatalogResolver.buildSeriesEntry(entry: entry).providerTMDBID == 42)
    }

    @Test func einFilmOhneJahrBleibtOhneJahr() {
        #expect(TrendingCatalogResolver.buildMovieEntry(entry: makeEntry(year: nil)).expectedYear == nil)
    }
}
