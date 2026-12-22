import Testing
@testable import IPTVSync

/// Reine Abgleichsregeln (B-780): Kennwort-Vorfilter, Film-Jahresregel (inkl. Alias-Rückfall),
/// Serien-Regel ohne Jahr.
@Suite("TrendingMatchRule")
struct TrendingMatchRuleTests {
    private func needle(_ title: String) throws -> TrendingMatchRule.Needle {
        try #require(TrendingMatchRule.Needle(rawTitle: title))
    }

    @Test func kennwortIstDasLaengsteToken() throws {
        let n = try needle("Avatar The Way of Water")
        #expect(n.keyword == "avatar")
    }

    @Test func vorfilterErkenntKennwortAlsTeilstring() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar The Way of Water")]
        #expect(TrendingMatchRule.passesKeywordPrefilter(
            rawNameLowercased: "avatar 4k the way of water", needles: needles
        ))
        #expect(!TrendingMatchRule.passesKeywordPrefilter(
            rawNameLowercased: "ein ganz anderer film", needles: needles
        ))
    }

    @Test func filmTreffernurMitJahrPlusMinusEins() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar")]
        #expect(TrendingMatchRule.matchesMovie(
            rawName: "Avatar (2009)", needles: needles, expectedYear: 2009, aliasYearFallback: nil
        ))
        #expect(TrendingMatchRule.matchesMovie(
            rawName: "Avatar (2010)", needles: needles, expectedYear: 2009, aliasYearFallback: nil
        ))
        #expect(!TrendingMatchRule.matchesMovie(
            rawName: "Avatar (2015)", needles: needles, expectedYear: 2009, aliasYearFallback: nil
        ))
    }

    @Test func filmOhneJedesJahrBleibtLuecke() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar")]
        #expect(!TrendingMatchRule.matchesMovie(
            rawName: "Avatar FHD", needles: needles, expectedYear: 2009, aliasYearFallback: nil
        ))
    }

    @Test func aliasJahrRettetEinenTitelOhneEigenesJahr() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar")]
        #expect(TrendingMatchRule.matchesMovie(
            rawName: "Avatar FHD", needles: needles, expectedYear: 2009, aliasYearFallback: 2009
        ))
    }

    @Test func ohneErwartetesJahrBleibtEsEineLuecke() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar")]
        #expect(!TrendingMatchRule.matchesMovie(
            rawName: "Avatar (2009)", needles: needles, expectedYear: nil, aliasYearFallback: nil
        ))
    }

    @Test func originaltitelTrifftWennDerLokalisierteTitelNichtPasst() throws {
        // Der Katalog führt den Film unter dem Originaltitel „Vácuo" — die lokalisierte Nadel
        // „Vazio" (TMDB-Titel in Inhaltssprache) passt hier nicht, die Original-Nadel schon.
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Vazio"), try needle("Vácuo")]
        #expect(TrendingMatchRule.matchesMovie(
            rawName: "Vácuo (2024)", needles: needles, expectedYear: 2024, aliasYearFallback: nil
        ))
    }

    @Test func serieOhneJahrTrifftExakt() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar")]
        #expect(TrendingMatchRule.matchesSeries(rawName: "Avatar", needles: needles))
    }

    @Test func avatarTrifftNichtAvatarDerLetzteAirbender() throws {
        let needles: Set<TrendingMatchRule.Needle> = [try needle("Avatar")]
        #expect(!TrendingMatchRule.matchesSeries(
            rawName: "Avatar: The Last Airbender", needles: needles
        ))
    }
}
