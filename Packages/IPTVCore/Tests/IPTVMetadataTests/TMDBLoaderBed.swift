import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

/// Gemeinsamer Prüfstand der Lader-Tests (B-902 PR 4a): TMDB-Antworten als kleine Bausteine, ein
/// Router, der **jede Anfrage mitzählt**, und ein Lader, dessen Zugangsfabrik wie in der App erst beim
/// Netzversuch gerufen wird. Löste `LoaderBed` (TheTVDB, bis B-902 PR 8) ab; `LoaderBed` hält nur noch
/// den gemeinsamen `AccessCounter`.
///
/// Die Sprache ist die aktuelle (`.current`): Der Speicher liest Bilder nur in der Inhaltssprache, in der
/// sie geholt wurden, und die Tests sollen nicht vom Testgerät abhängen.
enum TMDBLoaderBed {
    static func posterURL(_ id: Int) -> String { "https://image.tmdb.org/t/p/w500/p\(id).jpg" }
    static func backdropURL(_ id: Int) -> String { "https://image.tmdb.org/t/p/w1280/b\(id).jpg" }

    /// Ein Treffer der Titelsuche (`GET /3/search/movie|tv`); Poster und Szenenbild nach Wunsch.
    static func searchHit(
        _ id: Int, _ name: String, type: TitleMediaType = .movie, year: Int? = 1999,
        poster: Bool = true, backdrop: Bool = true
    ) -> String {
        var fields = [#""id":\#(id)"#]
        fields.append(type == .movie ? #""title":"\#(name)""# : #""name":"\#(name)""#)
        if let year { fields.append(#""\#(type == .movie ? "release_date" : "first_air_date")":"\#(year)-03-30""#) }
        if poster { fields.append(#""poster_path":"/p\#(id).jpg""#) }
        if backdrop { fields.append(#""backdrop_path":"/b\#(id).jpg""#) }
        fields.append(#""vote_average":8.1,"vote_count":500"#)
        return "{" + fields.joined(separator: ",") + "}"
    }

    static func search(_ hits: String...) -> String { #"{"results":[\#(hits.joined(separator: ","))]}"# }

    static let emptySearch = #"{"results":[]}"#

    /// `GET /3/movie|tv/{id}` — Kurz- und Vollabruf sehen für den Lader gleich aus.
    static func detail(_ id: Int, _ name: String, type: TitleMediaType = .movie, year: Int = 1999) -> String {
        searchHit(id, name, type: type, year: year)
    }

    /// Router für **einen** Film: Suche und Abruf unter seiner Nummer.
    static func movieRouter(_ id: Int, _ name: String) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: search(searchHit(id, name)))
        router.respond("/3/movie/\(id)", json: detail(id, name))
        return router
    }

    /// Wie `TMDBStoreFixture.details`, aber mit der aktuellen Inhaltssprache (siehe Typ-Doku).
    static func details(
        _ tmdbID: Int = 603, poster: String? = nil, backdrop: String? = nil,
        full: Bool = true, year: Int? = 1999, mediaType: TitleMediaType = .movie
    ) -> TMDBTitleDetails {
        TMDBStoreFixture.details(
            tmdbID, mediaType: mediaType, year: year, backdrop: backdrop, poster: poster, full: full,
            artworkLanguage: MetadataContentLanguage.current.rawValue
        )
    }

    struct Bed {
        let loader: CardArtworkLoader
        let store: TMDBTitleStore
        let container: ModelContainer
        let router: TMDBRoutedTransport
        let rejections: TMDBRejectionRecorder
        /// Wie oft die Zugangsfabrik gerufen wurde — „erst beim Netzversuch" ist sonst nur behauptet.
        let accessCalls: LoaderBed.AccessCounter
    }

    static func access(_ router: TMDBRoutedTransport, recorder: TMDBRejectionRecorder? = nil) -> TMDBAccess {
        .test(router, recorder: recorder, language: .current)
    }

    static func make(
        _ router: TMDBRoutedTransport,
        hasToken: Bool = true,
        maxConcurrent: Int = 3,
        missRetryInterval: TimeInterval = 15 * 60,
        failureCooldownThreshold: Int = 2,
        failureCooldownInterval: TimeInterval = 60,
        probe: PosterResolveProbe? = nil,
        maxMissMemoEntries: Int = CardArtworkLoader.defaultMaxMissMemoEntries,
        store existing: (TMDBTitleStore, ModelContainer)? = nil
    ) throws -> Bed {
        let (store, container) = try existing ?? TMDBStoreFixture.makeStore()
        let rejections = TMDBRejectionRecorder()
        let calls = LoaderBed.AccessCounter()
        let loader = CardArtworkLoader(
            store: store,
            makeAccess: {
                calls.increment()
                return hasToken ? access(router, recorder: rejections) : nil
            },
            maxConcurrentLookups: maxConcurrent,
            missRetryInterval: missRetryInterval,
            failureCooldownThreshold: failureCooldownThreshold,
            failureCooldownInterval: failureCooldownInterval,
            resolveProbe: probe,
            maxMissMemoEntries: maxMissMemoEntries
        )
        return Bed(loader: loader, store: store, container: container, router: router, rejections: rejections, accessCalls: calls)
    }
}
