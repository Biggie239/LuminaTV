import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// B-782 — Die Auswahlregel des Plakat-Karussells: Töpfe, Fenstergrenze, Dubletten, Deckel und die
/// drei Leerfälle. Rein, ohne Datenbank und ohne Oberfläche.
@Suite("CatalogHeroSelection")
struct CatalogHeroSelectionTests {
    private let sourceID = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Bausteine

    private func movie(
        _ streamID: String, name: String? = nil, group: String? = "Filme", addedDaysAgo: Double? = nil
    ) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID,
            name: name ?? streamID,
            groupTitle: group,
            kind: .vod,
            sourceID: sourceID,
            providerAddedAt: addedDaysAgo.map { now.addingTimeInterval(-$0 * 24 * 3600) }
        )
    }

    private func series(
        _ key: String, title: String? = nil, group: String? = "Serien", seenDaysAgo: Double? = nil
    ) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: group, seriesKey: key,
            displayTitle: title ?? key, logoURL: nil, episodeCount: 1,
            firstSeenAt: seenDaysAgo.map { now.addingTimeInterval(-$0 * 24 * 3600) }
        )
    }

    private func entry(_ title: String, tmdbID: Int = 1) -> TrendingEntry {
        TrendingEntry(
            id: tmdbID, title: title, originalTitle: nil, posterPath: "https://p/\(tmdbID).jpg",
            backdropPath: nil, plot: nil, year: nil, rating: nil
        )
    }

    private func match(
        _ title: String, tmdbID: Int = 1, _ resolution: TrendingResolution
    ) -> CatalogHeroTrendMatch {
        CatalogHeroTrendMatch(entry: entry(title, tmdbID: tmdbID), resolution: resolution)
    }

    private func rank(
        trending: [CatalogHeroTrendMatch] = [],
        recent: RecentCatalogAdditions = .movies([]),
        hidden: Set<String> = [],
        limit: Int = CatalogHeroSelection.candidateLimit,
        preferredGroupTitles: [String?] = []
    ) -> [CatalogHeroCandidate] {
        CatalogHeroSelection.rank(
            trending: trending, recent: recent,
            isGroupHidden: { hidden.contains($0 ?? "") }, now: now, limit: limit,
            preferredGroupTitles: preferredGroupTitles
        )
    }

    // MARK: - Topfreihenfolge

    /// Der Kern der Auswahlregel: Topf 1 („neu ∩ beliebt") steht vor allem anderen, und INNERHALB
    /// des Topfes entscheidet der Trend-Rang — also die Reihenfolge der Liste, nicht das Datum.
    @Test("Topf 1 steht vorn und folgt dem Trend-Rang")
    func potOneLeadsAndFollowsTheTrendRank() {
        let candidates = rank(
            trending: [
                // Rang 1: beliebt, aber alt → Topf 3.
                match("Alt", tmdbID: 10, .movie([movie("alt", addedDaysAgo: 400)])),
                // Rang 2 und 3: beliebt UND neu → Topf 1, in dieser Reihenfolge.
                match("NeuA", tmdbID: 11, .movie([movie("neuA", addedDaysAgo: 3)])),
                match("NeuB", tmdbID: 12, .movie([movie("neuB", addedDaysAgo: 20)]))
            ],
            recent: .movies([movie("frisch", addedDaysAgo: 1)])
        )

        #expect(candidates.map(\.title) == ["NeuA", "NeuB", "frisch", "Alt"])
        #expect(candidates.map(\.pot) == [.recentAndPopular, .recentAndPopular, .recent, .popular])
    }

    /// Die feste Auffüllreihenfolge über alle vier Töpfe — sie ist der Grund, warum der Kopf nie
    /// leer ist (Plan 4.3).
    @Test("Alle vier Toepfe kommen in fester Reihenfolge")
    func allFourPotsAppearInOrder() {
        let candidates = rank(
            trending: [
                match("beliebt-alt", tmdbID: 20, .movie([movie("b-alt", addedDaysAgo: 90)])),
                match("beliebt-neu", tmdbID: 21, .movie([movie("b-neu", addedDaysAgo: 2)]))
            ],
            recent: .movies([movie("neu", addedDaysAgo: 5), movie("uralt", addedDaysAgo: 900)])
        )

        #expect(candidates.map(\.pot) == [.recentAndPopular, .recent, .popular, .newest])
    }

    /// Innerhalb eines Topfes bleibt die Eingangsreihenfolge stehen. Für die Neuzugänge heißt das
    /// „neueste zuerst" — diese Ordnung stellt der `RecentAdditionsScanner` her und wird dort
    /// geprüft; hier zählt nur, dass die Auswahl sie nicht umsortiert.
    @Test("Die Reihenfolge der Neuzugaenge bleibt erhalten")
    func recentOrderIsPreserved() {
        let candidates = rank(
            recent: .movies([
                movie("a", addedDaysAgo: 1), movie("b", addedDaysAgo: 2), movie("c", addedDaysAgo: 3)
            ])
        )

        #expect(candidates.map(\.title) == ["a", "b", "c"])
    }

    // MARK: - Fenstergrenze

    /// Die Grenze schließt ein: Tag 30 gilt noch als neu, Tag 31 nicht mehr. Sichtbar wird das am
    /// Topf, nicht an einem Etikett — der Kopf schreibt nirgends „neu" hin.
    @Test("Tag 30 ist neu, Tag 31 nicht mehr")
    func windowBoundaryIsInclusiveAtDayThirty() {
        #expect(rank(recent: .movies([movie("x", addedDaysAgo: 30)])).first?.pot == .recent)
        #expect(rank(recent: .movies([movie("x", addedDaysAgo: 31)])).first?.pot == .newest)
    }

    /// Ohne Datum ist ein Titel nicht neu — er ist unbekannt. Das ist der Erstimport-Fall einer
    /// M3U-Playlist (Plan, Risiko 2): Er fällt in den Auffüll-Topf, nicht in „neu".
    @Test("Ohne Datum ist ein Titel nicht neu")
    func undatedTitlesAreNotRecent() {
        #expect(rank(recent: .movies([movie("x")])).first?.pot == .newest)
    }

    /// Ein Datum weit in der Zukunft kann nur von einer kaputten Panel-Uhr stammen. Es darf den
    /// Titel nicht als „neu" an die Spitze des Bildschirms heben.
    @Test("Ein kaputtes Zukunftsdatum zaehlt nicht als neu")
    func brokenFutureDatesDoNotCountAsRecent() {
        #expect(rank(recent: .movies([movie("x", addedDaysAgo: -30)])).first?.pot == .newest)
        // Bis zu einem Tag voraus bleibt toleriert (Panel-Uhrabweichung, nicht Defekt).
        #expect(rank(recent: .movies([movie("x", addedDaysAgo: -0.5)])).first?.pot == .recent)
    }

    /// Bei mehreren Fassungen entscheidet die JÜNGSTE — der Titel fühlt sich an der zuletzt
    /// hinzugekommenen Fassung fest.
    @Test("Bei mehreren Fassungen zaehlt die juengste")
    func newestVersionDecidesRecency() {
        let candidates = rank(
            trending: [match("Zwei", .movie([
                movie("alt", addedDaysAgo: 400), movie("neu", addedDaysAgo: 2)
            ]))]
        )

        #expect(candidates.first?.pot == .recentAndPopular)
    }

    // MARK: - Kein toter Tipp

    /// Ein Fehltreffer erzeugt keinen Kandidaten. Die stärkere Hälfte derselben Zusage steht im Typ
    /// selbst: `CatalogHeroTarget` hat gar keinen `.miss`-Fall, ein toter Tipp ist also nicht
    /// konstruierbar — das kann kein Test prüfen, nur der Compiler.
    @Test("Ein Fehltreffer wird nie ein Kandidat")
    func missesNeverBecomeCandidates() {
        #expect(rank(trending: [match("Fehlt", .miss)]).isEmpty)
    }

    /// Ein Titel, der nur noch in einer vom Nutzer ausgeblendeten Gruppe liegt, fällt vollständig
    /// weg — sonst führte der Tipp auf eine Detailseite, die es aus Sicht des Nutzers nicht gibt.
    @Test("Nur in ausgeblendeten Gruppen vorhanden heisst: faellt")
    func hiddenOnlyTitlesAreDropped() {
        let candidates = rank(
            trending: [match("Versteckt", .movie([movie("v", group: "Erwachsene")]))],
            hidden: ["Erwachsene"]
        )

        #expect(candidates.isEmpty)
    }

    /// Ist nur EINE von mehreren Fassungen ausgeblendet, bleibt der Titel — mit der sichtbaren
    /// Fassung, und ohne Auswahlblatt.
    @Test("Eine ausgeblendete Fassung laesst den Titel stehen")
    func hidingOneVersionKeepsTheTitle() {
        let candidates = rank(
            trending: [match("Zwei", .movie([
                movie("v", group: "Erwachsene"), movie("ok", group: "Filme")
            ]))],
            hidden: ["Erwachsene"]
        )

        guard case let .movie(versions)? = candidates.first?.target else {
            Issue.record("Erwartete ein Film-Ziel, bekam \(String(describing: candidates.first?.target))")
            return
        }
        #expect(versions.first.streamID == "ok")
        #expect(!versions.hasMultipleVersions)
    }

    /// Auch die Neuzugänge laufen durch den Ausblende-Filter — er greift beim Bauen, nicht beim
    /// Tippen, und deshalb an beiden Zuflüssen.
    @Test("Der Ausblende-Filter greift auch bei den Neuzugaengen")
    func hiddenGroupsAlsoFilterRecentAdditions() {
        let candidates = rank(
            recent: .movies([movie("v", group: "Erwachsene"), movie("ok", group: "Filme")]),
            hidden: ["Erwachsene"]
        )

        #expect(candidates.map(\.title) == ["ok"])
    }

    // MARK: - Dubletten

    /// Derselbe Titel in Topf 1 und Topf 2 erscheint einmal — und zwar im vorderen Topf.
    @Test("Dubletten zwischen den Toepfen erscheinen einmal")
    func duplicatesAcrossPotsAppearOnce() {
        let shared = movie("gleich", addedDaysAgo: 3)
        let candidates = rank(
            trending: [match("Gleich", .movie([shared]))],
            recent: .movies([shared, movie("anders", addedDaysAgo: 4)])
        )

        #expect(candidates.map(\.pot) == [.recentAndPopular, .recent])
        #expect(candidates.map(\.id).count == Set(candidates.map(\.id)).count)
    }

    /// Der schwierigere Fall: Der Trend-Treffer bündelt DREI Fassungen, und der Neuzugangs-Scan
    /// liefert eine davon einzeln. Ohne den Abgleich über alle Fassungen stünde derselbe Film
    /// zweimal im Kopf.
    @Test("Eine einzelne Fassung eines Mehrfachtreffers ist keine zweite Karte")
    func oneVersionOfAMultiHitIsNotASecondCard() {
        let a = movie("a", addedDaysAgo: 3)
        let b = movie("b", addedDaysAgo: 3)
        let candidates = rank(
            trending: [match("Gebuendelt", .movie([a, b]))],
            recent: .movies([b])
        )

        #expect(candidates.count == 1)
        #expect(candidates.first?.pot == .recentAndPopular)
    }

    // MARK: - Deckel und Leerfaelle

    @Test("Der Kandidaten-Deckel trunkiert sichtbar")
    func candidateLimitTruncates() {
        let rows = (0..<40).map { movie("m\($0)", addedDaysAgo: Double($0 + 1)) }

        #expect(rank(recent: .movies(rows), limit: 6).count == 6)
        #expect(rank(recent: .movies(rows), limit: 0).isEmpty)
    }

    @Test("Ohne Zufluss bleibt die Auswahl leer")
    func noInputYieldsNoCandidates() {
        #expect(rank().isEmpty)
        #expect(CatalogHeroSelection.slides(from: []) { _ in "https://p.jpg" }.isEmpty)
    }

    /// Der dritte Leerfall des Plans: kein TMDB-Schlüssel, also keine Trendliste. Der Kopf steht
    /// trotzdem — aus dem Katalog allein.
    @Test("Ohne Trendliste traegt der Katalog den Kopf allein")
    func theCatalogAloneCarriesTheHead() {
        let candidates = rank(recent: .m3uSeries([
            series("s1", seenDaysAgo: 2), series("s2", seenDaysAgo: 400)
        ]))

        #expect(candidates.map(\.pot) == [.recent, .newest])
        #expect(candidates.allSatisfy { $0.trendEntry == nil })
    }

    // MARK: - Slides

    @Test("Ein Kandidat ohne Plakat faellt, der naechste rueckt nach")
    func candidatesWithoutAPosterFallThrough() {
        let candidates = rank(recent: .movies([
            movie("ohne", addedDaysAgo: 1), movie("mit", addedDaysAgo: 2)
        ]))

        let slides = CatalogHeroSelection.slides(from: candidates, limit: 6) { candidate in
            candidate.title == "mit" ? "https://p/mit.jpg" : nil
        }

        #expect(slides.map(\.candidate.title) == ["mit"])
        #expect(slides.first?.posterURL == "https://p/mit.jpg")
    }

    @Test("Der Platz-Deckel greift auch, wenn mehr Plakate da waeren")
    func slideLimitApplies() {
        let candidates = rank(recent: .movies((0..<12).map { movie("m\($0)", addedDaysAgo: Double($0 + 1)) }))
        let slides = CatalogHeroSelection.slides(from: candidates) { _ in "https://p.jpg" }

        #expect(slides.count == CatalogHeroSelection.slideLimit)
        #expect(CatalogHeroSelection.slideLimit == 10)
    }

    /// Der Ausnahmefall aus Plan 4.4 Nr. 5: Hat KEIN Kandidat ein Plakat, zeigt der Kopf genau
    /// einen typografischen Platz — einer, weil eine Rotation zwischen gleich aussehenden Flächen
    /// sinnlos wäre.
    @Test("Ohne jedes Plakat bleibt genau ein Platz ohne Bild")
    func withoutAnyPosterExactlyOneSlideRemains() {
        let candidates = rank(recent: .movies([
            movie("a", addedDaysAgo: 1), movie("b", addedDaysAgo: 2)
        ]))

        let slides = CatalogHeroSelection.slides(from: candidates) { _ in nil }

        #expect(slides.count == 1)
        #expect(slides.first?.posterURL == nil)
        #expect(slides.first?.candidate.title == "a")
    }

    /// Ein einziger Kandidat ergibt einen einzigen Platz — der Kopf rotiert dann nicht.
    @Test("Ein Kandidat ergibt einen Platz")
    func aSingleCandidateYieldsASingleSlide() {
        let candidates = rank(recent: .movies([movie("nur", addedDaysAgo: 1)]))
        let slides = CatalogHeroSelection.slides(from: candidates) { _ in "https://p.jpg" }

        #expect(slides.count == 1)
    }

    // MARK: - Ziele

    /// Die drei Zielarten bleiben getrennt: Eine Xtream-Serie ist eine Kanalzeile, eine M3U-Serie
    /// eine Verzeichniszeile — die Detailseiten dahinter sind verschieden.
    @Test("Die drei Zielarten bleiben getrennt")
    func theThreeTargetKindsStaySeparate() {
        if case .xtreamSeries = rank(recent: .xtreamSeries([movie("x")])).first?.target {} else {
            Issue.record("Erwartete ein Xtream-Serien-Ziel")
        }
        if case .m3uSeries = rank(recent: .m3uSeries([series("s")])).first?.target {} else {
            Issue.record("Erwartete ein M3U-Serien-Ziel")
        }
    }

    /// Mehrfachfassungen sind am Ziel ablesbar — daraus baut die Oberfläche das Auswahlblatt
    /// „Welche Fassung?", ohne selbst nachzuzählen.
    @Test("Mehrfachfassungen sind am Ziel ablesbar")
    func multipleVersionsAreVisibleOnTheTarget() {
        guard case let .movie(versions)? = rank(
            trending: [match("Zwei", .movie([movie("a"), movie("b")]))]
        ).first?.target else {
            Issue.record("Erwartete ein Film-Ziel")
            return
        }

        #expect(versions.hasMultipleVersions)
        #expect(versions.all.count == 2)
    }

    /// Der leere Alt-Gruppentitel ist derselbe „Ohne Gruppe"-Eimer wie `nil` und darf nicht als
    /// leerer Untertitel durchschlagen.
    @Test("Ein leerer Gruppentitel wird zu keiner Kategorie")
    func emptyGroupTitleBecomesNoCategory() {
        #expect(rank(recent: .movies([movie("x", group: "")])).first?.groupTitle == nil)
    }

    /// Eine nichtleere Fassungsliste ist der Typ, der „kein toter Tipp" trägt — leer geht nicht.
    @Test("Eine leere Fassungsliste ist kein Ziel")
    func emptyVersionListIsNoTarget() {
        #expect(CatalogHeroVersions<CachedChannelSnapshot>([]) == nil)
    }
}

extension CatalogHeroSelectionTests {
    @Test("Die Sprachreserve haengt hinter der Spitze, ohne sie zu verdraengen")
    func languageReserveFollowsThePrimaryHead() {
        let english = (0..<10).map {
            movie("en\($0)", group: "EN | Filme", addedDaysAgo: Double($0 + 1))
        }
        let german = (0..<4).map {
            movie("de\($0)", group: "DE | Filme", addedDaysAgo: Double($0 + 20))
        }

        let candidates = rank(recent: .movies(english + german), limit: 6)
        let codes = candidates.compactMap {
            CatalogHeroSelection.languageCode(forGroupTitle: $0.groupTitle)
        }

        #expect(candidates.prefix(6).allSatisfy {
            CatalogHeroSelection.languageCode(forGroupTitle: $0.groupTitle) == "EN"
        })
        #expect(codes.filter { $0 == "DE" }.count == 4)
    }

    @Test("Eine Fassung in der gewaehlten Sprache genuegt der Pille")
    func oneMatchingVersionKeepsTheSlide() {
        #expect(CatalogHeroSelection.matchesLanguageFilter(
            "DE", groupTitles: ["EN | Filme", "DE | Filme"]
        ))
        #expect(CatalogHeroSelection.matchesLanguageFilter(
            "EN", groupTitles: ["EN | Filme", "DE | Filme"]
        ))
        #expect(!CatalogHeroSelection.matchesLanguageFilter(
            "FR", groupTitles: ["EN | Filme", "DE | Filme"]
        ))
        #expect(CatalogHeroSelection.matchesLanguageFilter("DE", groupTitles: ["Filme"]))
        #expect(CatalogHeroSelection.matchesLanguageFilter("DE", groupTitles: []))
    }

    @Test("Eine Start-Kategorie steht vor der anderen Fassung")
    func aStartCategoryLeadsTheOtherVersion() {
        let candidates = rank(
            trending: [match("Beide", .movie([
                movie("en", group: "EN | Filme", addedDaysAgo: 2),
                movie("de", group: "DE | Filme", addedDaysAgo: 1)
            ]))],
            preferredGroupTitles: ["DE | Filme"]
        )
        #expect(candidates.first?.groupTitle == "DE | Filme")
    }
}
