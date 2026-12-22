import Testing
import IPTVModels
@testable import IPTVMetadata

/// Vorrangregeln der Kacheln (B-902 PR 4a, Plan 5.1 und 5.3) als Entscheidungstabelle: je Feld die vier
/// Besetzungen „beide", „nur TMDB", „nur Anbieter", „keiner" — getrennt nach Güte der Zuordnung. Die
/// Erwartungen stehen ausgeschrieben, nicht aus der Regel berechnet.
@Suite struct TMDBCardRulesTests {
    private let tmdbPoster = "https://image.tmdb.org/t/p/w500/tmdb.jpg"
    private let providerPoster = "https://provider.example/cover.jpg"

    private func match(
        _ quality: TMDBMatchQuality, poster: String? = nil, rating: String? = nil, votes: Int? = nil, year: Int? = nil
    ) -> TMDBMatch {
        TMDBMatch(
            details: TMDBStoreFixture.details(603, year: year, poster: poster, rating: rating, voteCount: votes),
            quality: quality
        )
    }

    // MARK: - Plakat

    private struct PosterRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality?
        let tmdb: Bool
        let provider: Bool
        let expected: String?
        var testDescription: String { "\(quality.map { "\($0)" } ?? "ohne Treffer") tmdb=\(tmdb) anbieter=\(provider)" }
    }

    private static let tmdb = "https://image.tmdb.org/t/p/w500/tmdb.jpg"
    private static let provider = "https://provider.example/cover.jpg"

    private static let posterRows: [PosterRow] = [
        // vertrauenswürdig: TMDB gewinnt, der Anbieter füllt die Lücke
        PosterRow(quality: .trusted, tmdb: true, provider: true, expected: tmdb),
        PosterRow(quality: .trusted, tmdb: true, provider: false, expected: tmdb),
        PosterRow(quality: .trusted, tmdb: false, provider: true, expected: provider),
        PosterRow(quality: .trusted, tmdb: false, provider: false, expected: nil),
        // schwach: der Anbieter behält Vorrang, TMDB füllt nur die Lücke
        PosterRow(quality: .weak, tmdb: true, provider: true, expected: provider),
        PosterRow(quality: .weak, tmdb: true, provider: false, expected: tmdb),
        PosterRow(quality: .weak, tmdb: false, provider: true, expected: provider),
        PosterRow(quality: .weak, tmdb: false, provider: false, expected: nil),
        // ohne Treffer: nur der Anbieter kann etwas liefern
        PosterRow(quality: nil, tmdb: false, provider: true, expected: provider),
        PosterRow(quality: nil, tmdb: false, provider: false, expected: nil)
    ]

    @Test(arguments: posterRows)
    private func posterDecisionTable(_ row: PosterRow) {
        let found = row.quality.map { match($0, poster: row.tmdb ? tmdbPoster : nil) }
        let result = TMDBCardRules.poster(match: found, providerPoster: row.provider ? providerPoster : nil)
        #expect(result == row.expected)
    }

    @Test func blankProviderPostersCountAsMissing() {
        let trusted = match(.trusted, poster: nil)
        #expect(TMDBCardRules.poster(match: trusted, providerPoster: "  ") == nil)
        #expect(TMDBCardRules.poster(match: match(.weak, poster: tmdbPoster), providerPoster: "") == tmdbPoster)
        #expect(TMDBCardRules.poster(match: match(.weak, poster: tmdbPoster), providerPoster: nil) == tmdbPoster)
    }

    // MARK: - Wertung

    private struct RatingRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality?
        let tmdb: String?
        let votes: Int?
        let provider: String?
        let expected: String?
        var testDescription: String {
            "\(quality.map { "\($0)" } ?? "ohne Treffer") tmdb=\(tmdb ?? "-")/\(votes ?? 0) anbieter=\(provider ?? "-")"
        }
    }

    private static let ratingRows: [RatingRow] = [
        // beide
        RatingRow(quality: .trusted, tmdb: "7.4", votes: 500, provider: "6.1", expected: "7.4"),
        RatingRow(quality: .weak, tmdb: "7.4", votes: 500, provider: "6.1", expected: "6.1"),
        // nur TMDB
        RatingRow(quality: .trusted, tmdb: "7.4", votes: 500, provider: nil, expected: "7.4"),
        RatingRow(quality: .weak, tmdb: "7.4", votes: 500, provider: nil, expected: "7.4"),
        // nur Anbieter
        RatingRow(quality: .trusted, tmdb: nil, votes: nil, provider: "6.1", expected: "6.1"),
        RatingRow(quality: .weak, tmdb: nil, votes: nil, provider: "6.1", expected: "6.1"),
        RatingRow(quality: nil, tmdb: nil, votes: nil, provider: "6.1", expected: "6.1"),
        // keiner
        RatingRow(quality: .trusted, tmdb: nil, votes: nil, provider: nil, expected: nil),
        RatingRow(quality: .weak, tmdb: nil, votes: nil, provider: nil, expected: nil),
        RatingRow(quality: nil, tmdb: nil, votes: nil, provider: nil, expected: nil),
        // Mindeststimmen: 50 gilt, 49 nicht — dann entscheidet der Anbieter beziehungsweise niemand
        RatingRow(quality: .trusted, tmdb: "7.4", votes: 20, provider: "6.1", expected: "7.4"),
        RatingRow(quality: .trusted, tmdb: "7.4", votes: 19, provider: "6.1", expected: "6.1"),
        RatingRow(quality: .trusted, tmdb: "7.4", votes: 19, provider: nil, expected: nil),
        RatingRow(quality: .weak, tmdb: "7.4", votes: 20, provider: nil, expected: "7.4"),
        RatingRow(quality: .weak, tmdb: "7.4", votes: 19, provider: nil, expected: nil),
        RatingRow(quality: .trusted, tmdb: "7.4", votes: nil, provider: "6.1", expected: "6.1"),
        // eine Wertung von 0 kommt schon als „keine" an (`ProviderRating.normalized`): der Anbieter entscheidet
        RatingRow(quality: .trusted, tmdb: nil, votes: 900, provider: "6.1", expected: "6.1"),
        RatingRow(quality: .trusted, tmdb: nil, votes: 900, provider: nil, expected: nil)
    ]

    @Test(arguments: ratingRows)
    private func ratingDecisionTable(_ row: RatingRow) {
        let found = row.quality.map { match($0, rating: row.tmdb, votes: row.votes) }
        #expect(TMDBCardRules.rating(match: found, providerRating: row.provider) == row.expected)
    }

    /// B-909 PR 3: Die Herkunft folgt in jedem Zweig derselben Entscheidung wie der Wert.
    private struct OriginRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality?
        let tmdb: String?
        let votes: Int?
        let provider: String?
        let expected: TMDBCardRules.OriginRating?
        var testDescription: String {
            "\(quality.map { "\($0)" } ?? "ohne Treffer") tmdb=\(tmdb ?? "-")/\(votes ?? 0) anbieter=\(provider ?? "-")"
        }
    }

    private static let originRows: [OriginRow] = [
        // vertrauenswürdig mit genug Stimmen: TMDB
        OriginRow(quality: .trusted, tmdb: "7.4", votes: 500, provider: "6.1", expected: .init(value: "7.4", origin: .tmdb)),
        OriginRow(quality: .trusted, tmdb: "7.4", votes: 20, provider: nil, expected: .init(value: "7.4", origin: .tmdb)),
        // zu wenige Stimmen: Anbieter, sonst niemand
        OriginRow(quality: .trusted, tmdb: "7.4", votes: 19, provider: "6.1", expected: .init(value: "6.1", origin: .provider)),
        OriginRow(quality: .trusted, tmdb: "7.4", votes: 19, provider: nil, expected: nil),
        OriginRow(quality: .trusted, tmdb: "7.4", votes: nil, provider: "6.1", expected: .init(value: "6.1", origin: .provider)),
        // schwache Zuordnung: Anbieter zuerst, TMDB füllt nur die Lücke
        OriginRow(quality: .weak, tmdb: "7.4", votes: 500, provider: "6.1", expected: .init(value: "6.1", origin: .provider)),
        OriginRow(quality: .weak, tmdb: "7.4", votes: 500, provider: nil, expected: .init(value: "7.4", origin: .tmdb)),
        OriginRow(quality: .weak, tmdb: "7.4", votes: 19, provider: nil, expected: nil),
        // nur Anbieter, ohne Treffer, keiner
        OriginRow(quality: .trusted, tmdb: nil, votes: nil, provider: "6.1", expected: .init(value: "6.1", origin: .provider)),
        OriginRow(quality: nil, tmdb: nil, votes: nil, provider: "6.1", expected: .init(value: "6.1", origin: .provider)),
        OriginRow(quality: nil, tmdb: nil, votes: nil, provider: nil, expected: nil),
        OriginRow(quality: .weak, tmdb: nil, votes: nil, provider: "  ", expected: nil)
    ]

    @Test(arguments: originRows)
    private func ratingOriginDecisionTable(_ row: OriginRow) {
        let found = row.quality.map { match($0, rating: row.tmdb, votes: row.votes) }
        let result = TMDBCardRules.ratingWithOrigin(match: found, providerRating: row.provider)
        #expect(result == row.expected)
        // Wert und Herkunft kommen aus derselben Entscheidung wie die bestehende Schnittstelle.
        #expect(result?.value == TMDBCardRules.rating(match: found, providerRating: row.provider))
    }

    @Test func theMinimumVoteCountIsTwenty() {
        #expect(TMDBCardRules.minimumVoteCount == 20)
    }

    @Test func aRatingOfZeroFromTheServiceNeverReachesTheRule() async throws {
        // Der Client macht aus `vote_average: 0` ein `nil` (siehe `TMDBClientDecodingTests`); die Regel sieht es so.
        #expect(ProviderRating.normalized("0") == nil)
        #expect(ProviderRating.normalized("0.0") == nil)
        let zero = match(.trusted, rating: ProviderRating.normalized("0"), votes: 5_000)
        #expect(TMDBCardRules.rating(match: zero, providerRating: "5.5") == "5.5")
    }

    @Test func aBlankProviderRatingCountsAsMissing() {
        let trusted = match(.trusted, rating: "7.4", votes: 10)
        #expect(TMDBCardRules.rating(match: trusted, providerRating: "  ") == nil)
    }

    // MARK: - Jahr

    private struct YearRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality?
        let tmdb: Int?
        let provider: Int?
        let expected: Int?
        var testDescription: String {
            "\(quality.map { "\($0)" } ?? "ohne Treffer") tmdb=\(tmdb ?? 0) anbieter=\(provider ?? 0)"
        }
    }

    private static let yearRows: [YearRow] = [
        YearRow(quality: .trusted, tmdb: 1999, provider: 2000, expected: 1999),
        YearRow(quality: .weak, tmdb: 1999, provider: 2000, expected: 2000),
        YearRow(quality: .trusted, tmdb: 1999, provider: nil, expected: 1999),
        YearRow(quality: .weak, tmdb: 1999, provider: nil, expected: 1999),
        YearRow(quality: .trusted, tmdb: nil, provider: 2000, expected: 2000),
        YearRow(quality: .weak, tmdb: nil, provider: 2000, expected: 2000),
        YearRow(quality: nil, tmdb: nil, provider: 2000, expected: 2000),
        YearRow(quality: .trusted, tmdb: nil, provider: nil, expected: nil),
        YearRow(quality: .weak, tmdb: nil, provider: nil, expected: nil),
        YearRow(quality: nil, tmdb: nil, provider: nil, expected: nil),
        // 0 und negative Jahre sind Platzhalter
        YearRow(quality: .trusted, tmdb: 0, provider: 2000, expected: 2000),
        YearRow(quality: .weak, tmdb: 1999, provider: 0, expected: 1999),
        YearRow(quality: .weak, tmdb: nil, provider: -3, expected: nil)
    ]

    @Test(arguments: yearRows)
    private func yearDecisionTable(_ row: YearRow) {
        let found = row.quality.map { match($0, year: row.tmdb) }
        #expect(TMDBCardRules.year(match: found, providerYear: row.provider) == row.expected)
    }
}
