import Foundation
import Testing
@testable import IPTVMetadata

/// Nachsichtiger Parser der MDBList-Antworten (B-909).
@Suite struct MDBListDTOsTests {
    private func parse(_ json: String) throws -> ExternalRatings {
        try MDBListDTOs.ratings(from: Data(json.utf8))
    }

    private func entry(_ source: String, _ value: String, votes: String = "null") -> String {
        #"{"source":"\#(source)","value":\#(value),"score":null,"votes":\#(votes),"url":null}"#
    }

    private func response(_ entries: String...) -> String {
        MDBListFixtures.title(ratings: "[" + entries.joined(separator: ",") + "]")
    }

    // MARK: - Echte Antworten

    @Test func theMovieFromTheSpikeYieldsAllFourRatings() throws {
        let ratings = try parse(MDBListFixtures.movie)
        #expect(ratings.imdb == ExternalRatings.IMDb(value: 8.7, votes: 2_295_595))
        #expect(ratings.rottenTomatoes == 83)
        #expect(ratings.metacritic == 73)
        #expect(ratings.letterboxd == 4.2)
        #expect(!ratings.isEmpty)
    }

    @Test func theSeriesFromTheSpikeHasNoLetterboxd() throws {
        let ratings = try parse(MDBListFixtures.show)
        #expect(ratings.imdb == ExternalRatings.IMDb(value: 9.5, votes: 2_707_683))
        #expect(ratings.rottenTomatoes == 96)
        #expect(ratings.metacritic == 87)
        #expect(ratings.letterboxd == nil, "Eintrag da, Wert null: entfällt")
    }

    @Test func urlMayBeNumberTextOrNull() throws {
        for url in ["172", #""/m/x""#, "null", "[1,2]", #"{"a":1}"#, "true"] {
            let json = MDBListFixtures.title(ratings: #"[{"source":"imdb","value":7.5,"votes":10,"url":\#(url)}]"#)
            #expect(try parse(json).imdb == ExternalRatings.IMDb(value: 7.5, votes: 10), "url=\(url)")
        }
    }

    @Test func scoreMayBeWholeFractionalOrNull() throws {
        for score in ["84", "89.0", "null", #""x""#] {
            let json = MDBListFixtures.title(ratings: #"[{"source":"metacritic","value":70,"score":\#(score)}]"#)
            #expect(try parse(json).metacritic == 70, "score=\(score)")
        }
    }

    // MARK: - Quellen

    @Test func unknownSourcesAreIgnored() throws {
        let json = response(
            entry("popcorn", "85"), entry("metacriticuser", "8.9"), entry("tmdb", "82"),
            entry("trakt", "87"), entry("rogerebert", "3.0")
        )
        #expect(try parse(json).isEmpty)
    }

    @Test func aNullValueDropsTheRating() throws {
        #expect(try parse(response(entry("imdb", "null"), entry("tomatoes", "null"))).isEmpty)
    }

    @Test func ratingsListMissingIsEmpty() throws {
        #expect(try parse(#"{"title":"x"}"#).isEmpty)
        #expect(try parse(#"{"ratings":null}"#).isEmpty)
        #expect(try parse(#"{"ratings":"kaputt"}"#).isEmpty)
        #expect(try parse(#"{"ratings":{"source":"imdb","value":7}}"#).isEmpty)
        #expect(try parse("{}").isEmpty)
    }

    @Test func oneBrokenEntryOnlyDropsItself() throws {
        let json = MDBListFixtures.title(ratings: """
        [{"source":"imdb","value":8.0,"votes":5},
         "kaputt", 42, null, [1],
         {"source":"tomatoes","value":"viel"},
         {"source":7,"value":50},
         {"source":"metacritic","value":61}]
        """)
        let ratings = try parse(json)
        #expect(ratings.imdb == ExternalRatings.IMDb(value: 8.0, votes: 5))
        #expect(ratings.rottenTomatoes == nil)
        #expect(ratings.metacritic == 61)
    }

    @Test func notAnObjectIsABadResponse() {
        for json in ["[]", "42", "\"text\"", "null", "{kaputt", "", "<html>"] {
            #expect(throws: MDBListError.badResponse, "\(json)") { try parse(json) }
        }
    }

    @Test func theFirstUsableEntryPerSourceWins() throws {
        let json = response(entry("imdb", "0"), entry("imdb", "7.0"), entry("imdb", "9.0"))
        #expect(try parse(json).imdb?.value == 7.0)
    }

    // MARK: - Zahlenregel je Dienst

    @Test func imdbRange() throws {
        #expect(try parse(response(entry("imdb", "10"))).imdb?.value == 10)
        #expect(try parse(response(entry("imdb", "0.1"))).imdb?.value == 0.1)
        for raw in ["0", "-1", "10.1", "93", "1e999"] {
            #expect(try parse(response(entry("imdb", raw))).imdb == nil, "imdb=\(raw)")
        }
    }

    @Test func percentServicesRoundToWholeNumbersAndAreLimitedTo100() throws {
        #expect(try parse(response(entry("tomatoes", "100"))).rottenTomatoes == 100)
        #expect(try parse(response(entry("tomatoes", "92.6"))).rottenTomatoes == 93)
        #expect(try parse(response(entry("metacritic", "73.4"))).metacritic == 73)
        #expect(try parse(response(entry("metacritic", "1"))).metacritic == 1)
        for raw in ["0", "-5", "100.5", "101", "0.4"] {
            #expect(try parse(response(entry("tomatoes", raw))).rottenTomatoes == nil, "tomatoes=\(raw)")
            #expect(try parse(response(entry("metacritic", raw))).metacritic == nil, "metacritic=\(raw)")
        }
    }

    @Test func letterboxdRange() throws {
        #expect(try parse(response(entry("letterboxd", "5"))).letterboxd == 5)
        #expect(try parse(response(entry("letterboxd", "3.8"))).letterboxd == 3.8)
        for raw in ["0", "-1", "5.1", "84"] {
            #expect(try parse(response(entry("letterboxd", raw))).letterboxd == nil, "letterboxd=\(raw)")
        }
    }

    @Test func negativeVotesDropOnlyTheVotes() throws {
        let ratings = try parse(response(entry("imdb", "7.1", votes: "-3")))
        #expect(ratings.imdb == ExternalRatings.IMDb(value: 7.1, votes: nil))
    }

    @Test func votesMayBeMissingOrNull() throws {
        #expect(try parse(response(entry("imdb", "7.1"))).imdb?.votes == nil)
        #expect(try parse(response(#"{"source":"imdb","value":7.1}"#)).imdb?.votes == nil)
        #expect(try parse(response(entry("imdb", "7.1", votes: "1200.0"))).imdb?.votes == 1200)
    }

    @Test func aWholeNumberValueIsAccepted() throws {
        #expect(try parse(response(entry("imdb", "8"))).imdb?.value == 8)
    }

    // MARK: - Kodierung

    @Test func ratingsSurviveAnEncodeDecodeRoundTrip() throws {
        let original = try parse(MDBListFixtures.movie)
        let decoded = try JSONDecoder().decode(ExternalRatings.self, from: try JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    @Test func emptyRatingsAreEmpty() {
        #expect(ExternalRatings().isEmpty)
        #expect(!ExternalRatings(metacritic: 5).isEmpty)
    }

    // MARK: - Kontoantwort

    @Test func accountReadsNameAndQuotaOnly() throws {
        let account = try MDBListDTOs.account(from: Data(MDBListFixtures.account().utf8))
        #expect(account.username == "erfundener_nutzer")
        #expect(account.quota == MDBListQuota(limit: 1000, remaining: 997, resetAt: Date(timeIntervalSince1970: 1_795_478_400)))
    }

    @Test func accountQuotaNeedsAllThreeFieldsAndNoNegatives() throws {
        let missing = #"{"username":"x","rate_limit":1000,"rate_limit_remaining":5}"#
        #expect(try MDBListDTOs.account(from: Data(missing.utf8)).quota == nil)
        let negative = #"{"username":"x","rate_limit":1000,"rate_limit_remaining":-1,"rate_limit_reset":1795478400}"#
        #expect(try MDBListDTOs.account(from: Data(negative.utf8)).quota == nil)
        let wrongType = #"{"username":"x","rate_limit":"viel","rate_limit_remaining":5,"rate_limit_reset":1795478400}"#
        #expect(try MDBListDTOs.account(from: Data(wrongType.utf8)).quota == nil)
    }

    @Test func accountWithoutUsernameOrObjectIsBad() {
        for json in [#"{"name":"x"}"#, #"{"username":7}"#, "[]", "kaputt"] {
            #expect(throws: MDBListError.badResponse, "\(json)") {
                try MDBListDTOs.account(from: Data(json.utf8))
            }
        }
    }
}
