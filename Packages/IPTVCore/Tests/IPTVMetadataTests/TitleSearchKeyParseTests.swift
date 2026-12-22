import Testing
@testable import IPTVMetadata

/// `TitleSearchKey.parse(_:)` (B-780) ist die Umkehrung von `make(title:mediaType:year:)`,
/// inklusive des `-`-Platzhalters für „kein Jahr bekannt".
@Suite("TitleSearchKey.parse")
struct TitleSearchKeyParseTests {
    @Test func parseIstDieUmkehrungVonMakeMitJahr() throws {
        let key = try #require(TitleSearchKey.make(title: "Avatar", mediaType: .movie, year: 2009))
        let parsed = try #require(TitleSearchKey.parse(key))

        #expect(parsed.mediaType == .movie)
        #expect(parsed.cleanedTitle == "avatar")
        #expect(parsed.year == 2009)
    }

    @Test func parseIstDieUmkehrungVonMakeOhneJahr() throws {
        let key = try #require(TitleSearchKey.make(title: "Breaking Bad", mediaType: .tv, year: nil))
        let parsed = try #require(TitleSearchKey.parse(key))

        #expect(parsed.mediaType == .tv)
        #expect(parsed.cleanedTitle == "breaking bad")
        #expect(parsed.year == nil)
    }

    @Test func unbekannteMedienartLiefertNil() {
        #expect(TitleSearchKey.parse("radio|titel|2020") == nil)
    }

    @Test func fehlendesTrennzeichenLiefertNil() {
        #expect(TitleSearchKey.parse("movie-titel-2020") == nil)
    }

    @Test func leererTitelLiefertNil() {
        #expect(TitleSearchKey.parse("movie||2020") == nil)
    }
}
