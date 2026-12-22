import Testing
import IPTVModels

@Suite struct ChannelTitleFilterTests {
    @Test func promoHashMarkersAreHidden() {
        #expect(ChannelTitleFilter.isPromoPlaceholder("#### ab 2026 ####"))
        #expect(ChannelTitleFilter.isPromoPlaceholder("### DEUTSCHE FILME ###"))
        #expect(ChannelTitleFilter.isPromoPlaceholder("  #### Promo ####  "))
        #expect(ChannelTitleFilter.isPromoPlaceholder("########"))
    }

    @Test func normalTitlesRemainVisible() {
        #expect(!ChannelTitleFilter.isPromoPlaceholder("Masters of the Universe (2026)"))
        #expect(!ChannelTitleFilter.isPromoPlaceholder("Passenger (2026)"))
        #expect(!ChannelTitleFilter.isPromoPlaceholder("C#"))
        #expect(!ChannelTitleFilter.isPromoPlaceholder("Hashtag #1"))
        #expect(!ChannelTitleFilter.isPromoPlaceholder(""))
    }

    @Test func filteringDropsOnlyPromoPlaceholders() {
        let titles = [
            "Passenger (2026)",
            "#### ab 2026 ####",
            "The Furious (2026)",
            "### Promo ###"
        ]
        #expect(ChannelTitleFilter.visibleTitles(in: titles) == [
            "Passenger (2026)",
            "The Furious (2026)"
        ])
    }

    /// B-607: Die Senderlisten paginieren über rohe Katalog-Offsets, und der Live-Zap-Kontext
    /// ist ebenfalls ein roher Index. Deshalb müssen die Ursprungspositionen erhalten bleiben —
    /// sonst zentriert das Zapping auf den falschen Sender, sobald ein Promo-Eintrag davor liegt.
    @Test func visiblePageKeepsRawCatalogPositions() {
        let page = ["#### ab 2026 ####", "Das Erste", "### Promo ###", "ZDF"]
        let result = ChannelTitleFilter.visiblePage(page, pageOffset: 200) { $0 }
        #expect(result.elements == ["Das Erste", "ZDF"])
        #expect(result.rawOffsets == [201, 203])
    }

    /// Erste Seite: Der Offset-Nullpunkt darf nicht verrutschen.
    @Test func visiblePageStartsAtTheGivenOffset() {
        let result = ChannelTitleFilter.visiblePage(["Das Erste", "#### X ####"], pageOffset: 0) { $0 }
        #expect(result.elements == ["Das Erste"])
        #expect(result.rawOffsets == [0])
    }

    /// Eine Seite aus lauter Promo-Einträgen liefert nichts Sichtbares — die Pagination muss
    /// trotzdem weiterlaufen können, deshalb bleibt die Seitenlänge Sache des Aufrufers.
    @Test func visiblePageCanBeCompletelyEmpty() {
        let result = ChannelTitleFilter.visiblePage(["#### A ####", "#### B ####"], pageOffset: 50) { $0 }
        #expect(result.elements.isEmpty)
        #expect(result.rawOffsets.isEmpty)
    }

    /// Ohne Promo-Einträge ist es eine reine Durchreiche mit fortlaufenden Positionen.
    @Test func visiblePagePassesCleanPagesThrough() {
        let result = ChannelTitleFilter.visiblePage(["A", "B", "C"], pageOffset: 10) { $0 }
        #expect(result.elements == ["A", "B", "C"])
        #expect(result.rawOffsets == [10, 11, 12])
    }
}
