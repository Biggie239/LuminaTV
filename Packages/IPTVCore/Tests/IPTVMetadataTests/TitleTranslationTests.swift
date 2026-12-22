import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// B-975: Ein Titel, den TMDB nur im Original kennt, ist keine Übersetzung — dann gilt auf Bühne und Detailseite
/// der Katalogname.
@Suite struct TitleTranslationTests {
    private func dto(title: String, original: String, language: String?) throws -> TMDBTitleDTO {
        var fields: [String: Any] = ["id": 1, "title": title, "original_title": original]
        fields["original_language"] = language
        return try JSONDecoder().decode(TMDBTitleDTO.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func match(
        _ title: String?, original: String?, quality: TMDBMatchQuality = .trusted
    ) -> TMDBMatch {
        TMDBMatch(
            details: TMDBTitleDetails(
                tmdbID: 1, mediaType: .movie, matchedTitle: title, matchedOriginalTitle: original,
                artworkLanguage: MetadataContentLanguage.german.rawValue
            ),
            quality: quality
        )
    }

    // MARK: - Erkennung in der TMDB-Antwort

    @Test func aFrenchOriginalWithoutAGermanTitleIsNotATranslation() throws {
        let dto = try dto(title: "Le Comte", original: "Le Comte", language: "fr")
        let partial = dto.partialDetails(mediaType: .movie, language: .german)
        #expect(partial.matchedTitle == nil)
        #expect(partial.matchedOriginalTitle == "Le Comte")
    }

    @Test func aTranslatedTitleStays() throws {
        let dto = try dto(title: "Der Graf", original: "Le Comte", language: "fr")
        #expect(dto.translatedTitle(.german) == "Der Graf")
    }

    @Test func anOriginalInTheContentLanguageIsItsOwnTitle() throws {
        #expect(try dto(title: "Das Boot", original: "Das Boot", language: "de").translatedTitle(.german) == "Das Boot")
        #expect(try dto(title: "The Matrix", original: "The Matrix", language: "en").translatedTitle(.english) == "The Matrix")
    }

    @Test func withoutAnOriginalLanguageATitleEqualToTheOriginalIsUnproven() throws {
        #expect(try dto(title: "Le Comte", original: "Le Comte", language: nil).translatedTitle(.german) == nil)
        #expect(try dto(title: "Der Graf", original: "Le Comte", language: nil).translatedTitle(.german) == "Der Graf")
    }

    // MARK: - Anzeigeregel

    @Test(arguments: [
        ("EN - The Count (2024) 4K", "EN - The Count (2024) 4K"), // anderer Name: Katalogname
        ("FR - LE COMTE (2024) 4K", "Le Comte"),                  // derselbe Name: saubere Schreibweise
    ])
    func withoutATranslationTheCatalogNameDecides(provider: String, expected: String) {
        #expect(MetadataPriority.title(
            enriched: match(nil, original: "Le Comte"), providerTitle: provider, contentLanguage: .german
        ) == expected)
    }

    @Test func withoutACatalogNameTheOriginalIsBetterThanNothing() {
        #expect(MetadataPriority.title(
            enriched: match(nil, original: "Le Comte"), providerTitle: " ", contentLanguage: .german
        ) == "Le Comte")
        #expect(MetadataPriority.title(
            enriched: match(nil, original: "Le Comte", quality: .weak), providerTitle: nil, contentLanguage: .german
        ) == nil, "Eine schwache Zuordnung liefert nie einen Titel.")
    }

    private struct TrendRow: Sendable {
        let listTitle: String
        let language: String?
        let catalogTitle: String
        let catalogID: Int?
        let expected: String
    }

    /// Ein Listeneintrag zählt wie jeder Treffer: nur vertrauenswürdig (Nummer oder Jahr) und nur übersetzt.
    @Test(arguments: [
        TrendRow(listTitle: "Der Graf", language: "fr", catalogTitle: "The Count", catalogID: 1, expected: "Der Graf"),
        TrendRow(listTitle: "Der Graf", language: "fr", catalogTitle: "The Count (2024)", catalogID: nil, expected: "Der Graf"),
        TrendRow(listTitle: "Der Graf", language: "fr", catalogTitle: "The Count", catalogID: nil, expected: "The Count"),
        TrendRow(listTitle: "Der Graf", language: "fr", catalogTitle: "The Count", catalogID: 2, expected: "The Count"),
        TrendRow(listTitle: "Le Comte", language: "fr", catalogTitle: "The Count", catalogID: 1, expected: "The Count"),
        TrendRow(listTitle: "Le Comte", language: nil, catalogTitle: "The Count", catalogID: 1, expected: "The Count"),
    ])
    private func aTrendEntryFollowsTheSameRule(row: TrendRow) throws {
        let entry = TrendingEntry(
            id: 1, title: row.listTitle, originalTitle: "Le Comte", posterPath: nil, backdropPath: nil, plot: nil,
            year: 2024, rating: nil, originalLanguage: row.language
        )
        let identity = try #require(EnrichmentIdentity(
            title: row.catalogTitle, mediaType: .movie, providerTMDBID: row.catalogID
        ))
        #expect(MetadataPriority.title(
            enriched: entry.match(for: identity, contentLanguage: .german), providerTitle: row.catalogTitle,
            contentLanguage: .german
        ) == row.expected)
    }

    @Test func aTrendEntryStoredBeforeTheFieldStaysReadable() throws {
        let old = Data(#"{"id":1,"title":"Der Graf","aliases":[]}"#.utf8)
        #expect(try JSONDecoder().decode(TrendingEntry.self, from: old).originalLanguage == nil)
    }

    // MARK: - Bestand von vor der Regel

    /// Alte Volldetail-Zeilen mit unbelegtem Titel holt die Detailseite einmal neu; ihre Bilder gelten weiter.
    @Test func onlyOldRowsWithAnUnprovenTitleNeedANewDetailFetch() async throws {
        let (store, container) = try TMDBStoreFixture.makeStore()
        let context = ModelContext(container)
        func insert(_ id: Int, title: String, version: Int) {
            let row = CachedTMDBTitle(tmdbID: id, mediaTypeRawValue: TitleMediaType.movie.rawValue)
            row.matchedTitle = title
            row.matchedOriginalTitle = title == "Das Boot" ? title : "Le Comte"
            row.hasFullDetails = true
            row.backdropURL = "https://image.tmdb.org/t/p/w1280/a.jpg"
            row.artworkVersion = version
            row.artworkLanguage = MetadataContentLanguage.german.rawValue
            context.insert(row)
        }
        insert(1, title: "Le Comte", version: 1)
        insert(2, title: "Der Graf", version: 1)
        insert(3, title: "Das Boot", version: 2)
        try context.save()

        func isFull(_ id: Int) async throws -> Bool? {
            try await store.cachedWork(tmdbID: id, mediaType: .movie, contentLanguage: .german)?.hasFullDetails
        }
        #expect(try await isFull(1) == false)
        #expect(try await isFull(2) == true)
        #expect(try await isFull(3) == true)
        let unproven = try #require(try await store.cachedWork(tmdbID: 1, mediaType: .movie, contentLanguage: .german))
        #expect(unproven.matchedTitle == nil && unproven.matchedOriginalTitle == "Le Comte" && unproven.backdropURL != nil)
        #expect(try await store.cachedWork(tmdbID: 3, mediaType: .movie, contentLanguage: .german)?.matchedTitle == "Das Boot")
        let identity = try #require(EnrichmentIdentity(title: "Le Comte", mediaType: .movie, providerTMDBID: 1))
        #expect(try await store.identitiesWithBackdrop([identity], contentLanguage: .german) == [identity])
    }
}
