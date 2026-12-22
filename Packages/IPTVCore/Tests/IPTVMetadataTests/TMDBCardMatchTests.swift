import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// `cachedMatch` und `cardMatch` des Kartenladers (B-902 PR 4a): Plakat **und** Wertung hängen an einer
/// Zeile; kalt kostet das genau eine Anfrage, warm keine.
@Suite struct TMDBCardMatchTests {
    private typealias Bed = TMDBLoaderBed

    private func identity(id: Int? = nil) throws -> EnrichmentIdentity {
        try #require(EnrichmentIdentity(title: "The Matrix", mediaType: .movie, providerTMDBID: id))
    }

    @Test func aColdNameLookupCostsExactlyOneRequestAndAWarmOneNone() async throws {
        let bed = try Bed.make(Bed.movieRouter(603, "The Matrix"))

        let cold = await bed.loader.cardMatch(try identity())
        #expect(cold?.details.tmdbID == 603)
        #expect(cold?.details.posterURL == Bed.posterURL(603))
        #expect(cold?.details.voteCount == 500)
        #expect(bed.router.urls.count == 1)

        let warm = await bed.loader.cardMatch(try identity())
        #expect(warm == cold)
        #expect(bed.router.urls.count == 1, "Warm: keine weitere Anfrage.")
    }

    @Test func aColdLookupByProviderIDCostsOneRequestAndIsTrusted() async throws {
        let bed = try Bed.make(Bed.movieRouter(603, "The Matrix"))

        let match = await bed.loader.cardMatch(try identity(id: 603))

        #expect(bed.router.paths == ["/3/movie/603"])
        #expect(match?.quality == .trusted)
        #expect(await bed.loader.cardMatch(try identity(id: 603)) == match)
        #expect(bed.router.urls.count == 1)
    }

    @Test func theQualityFollowsTheCatalogYear() async throws {
        let bed = try Bed.make(Bed.movieRouter(603, "The Matrix"))

        #expect(await bed.loader.cardMatch(try identity())?.quality == .weak, "Ohne Kennung und ohne Jahr.")
        #expect(await bed.loader.cachedMatch(try identity(), catalogYear: 1999)?.quality == .trusted)
        #expect(await bed.loader.cachedMatch(try identity(), catalogYear: 2001)?.quality == .weak)
        #expect(await bed.loader.cachedMatch(try identity(), catalogYear: nil)?.quality == .weak)
        #expect(bed.router.urls.count == 1, "Die Güte wird beim Lesen berechnet, nicht nachgeladen.")
    }

    @Test func aTitleYearInTheCatalogNameCountsWithoutAnExplicitYear() async throws {
        let bed = try Bed.make(Bed.movieRouter(603, "The Matrix"))
        let named = try #require(EnrichmentIdentity(title: "The Matrix (1999)", mediaType: .movie))

        #expect(await bed.loader.cardMatch(named)?.quality == .trusted)
    }

    @Test func cachedMatchNeverGoesToTheNetwork() async throws {
        let bed = try Bed.make(Bed.movieRouter(603, "The Matrix"))

        #expect(await bed.loader.cachedMatch(try identity()) == nil)
        #expect(await bed.loader.cachedMatch(try identity(id: 603)) == nil)
        #expect(bed.router.urls.isEmpty)
        #expect(bed.accessCalls.count == 0)
    }

    /// B-972: Der Bestand einer ganzen Seite liest sich wie viele einzelne `cachedMatch`, ohne Netz und ohne Lücken zu erfinden.
    @Test func cachedMatchesReadLikeSingleLookupsWithoutNetwork() async throws {
        let bed = try Bed.make(Bed.movieRouter(603, "The Matrix"))
        let byID = try identity(id: 603)
        let named = try #require(EnrichmentIdentity(title: "The Matrix (1999)", mediaType: .movie))
        let unknown = try #require(EnrichmentIdentity(title: "Unbekannt", mediaType: .movie))
        #expect(await bed.loader.cachedMatches([byID, named, unknown]).isEmpty)
        #expect(bed.router.urls.isEmpty)
        _ = await bed.loader.cardMatch(byID)
        _ = await bed.loader.cardMatch(named)
        let requests = bed.router.urls.count

        let found = await bed.loader.cachedMatches([byID, named, unknown, byID])

        #expect(Set(found.keys) == [byID, named])
        #expect(found[byID] == (await bed.loader.cachedMatch(byID, catalogYear: nil)))
        #expect(found[named] == (await bed.loader.cachedMatch(named, catalogYear: 1999)))
        #expect(bed.router.urls.count == requests)
    }

    @Test func noHitIsNilAndRememberedWithoutASecondRequest() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router)
        let now = Date()

        #expect(await bed.loader.cardMatch(try identity(), now: now) == nil)
        #expect(await bed.loader.cardMatch(try identity(), now: now.addingTimeInterval(60)) == nil)
        #expect(bed.router.urls.count == 1)
    }

    @Test func aWarmCacheServesWithoutAnyAccess() async throws {
        let bed = try Bed.make(TMDBRoutedTransport(), hasToken: false)
        let key = try identity().searchKey
        try await bed.store.store(Bed.details(603, poster: Bed.posterURL(603)), searchKey: key)

        let match = await bed.loader.cardMatch(try identity())

        #expect(match?.details.tmdbID == 603)
        #expect(bed.accessCalls.count == 0)
    }

    @Test func aFailedLookupGivesNilAndStoresNothing() async throws {
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: URLError(.notConnectedToInternet))
        let bed = try Bed.make(router)

        #expect(await bed.loader.cardMatch(try identity()) == nil)
        #expect(await bed.loader.cachedMatch(try identity()) == nil)
    }
}
