import Testing
@testable import IPTVDesignSystem

@Suite struct HeroSlideSelectionTests {
    @Test func pickRespectsTheLimitAndKeepsCandidates() {
        let candidates = (1...20).map { "id-\($0)" }
        let picked = HeroSlideSelection.pick(candidates: candidates, seed: 7, limit: 6)
        #expect(picked.count == 6)
        #expect(Set(picked).count == 6)
        #expect(Set(picked).isSubset(of: Set(candidates)))
    }

    @Test func pickReturnsEverythingWhenFewerThanLimit() {
        let candidates = ["a", "b", "c"]
        let picked = HeroSlideSelection.pick(candidates: candidates, seed: 7, limit: 6)
        #expect(Set(picked) == Set(candidates))
    }

    @Test func pickIsStableForTheSameSeed() {
        let candidates = (1...20).map { "id-\($0)" }
        #expect(
            HeroSlideSelection.pick(candidates: candidates, seed: 7, limit: 6)
                == HeroSlideSelection.pick(candidates: candidates, seed: 7, limit: 6)
        )
    }

    @Test func pickHandlesEmptyInput() {
        #expect(HeroSlideSelection.pick(candidates: [], seed: 7, limit: 6).isEmpty)
    }
}

/// Das Sammeln der Bühnen-Kandidaten (B-706).
///
/// **Was hier auf dem Spiel steht:** Bis B-706 zog die Bühne drei zufällige Fenster aus der
/// alphabetisch sortierten Kategorie. Bei zwölftausend Titeln landete sie damit praktisch nie bei
/// den neuen — für den Nutzer sah es aus, als zöge sie wahllos aus dem ganzen Katalog. Jede Zusage
/// hier ist eine Zusage darüber, dass genau das nicht mehr passieren kann.
@Suite struct HeroCandidateCollectorTests {

    /// Ein Katalog, dessen Einträge in „neueste zuerst"-Reihenfolge geliefert werden.
    private struct Katalog {
        let titel: [String]
        /// Welche Ränge ein Szenenbild tragen — nur die dürfen in den Topf.
        let mitBild: Set<Int>
        private(set) var gelesenSeiten = 0

        init(anzahl: Int, mitBild: Set<Int>) {
            titel = (0..<anzahl).map { "titel-\($0)" }
            self.mitBild = mitBild
        }

        mutating func seite(
            offset: Int, limit: Int
        ) -> HeroSlideSelection.CandidatePage<String> {
            gelesenSeiten += 1
            guard offset < titel.count else {
                return HeroSlideSelection.CandidatePage(elements: [], hasMore: false)
            }
            let zeilen = Array(titel[offset..<Swift.min(offset + limit, titel.count)])
            return HeroSlideSelection.CandidatePage(
                elements: zeilen, hasMore: zeilen.count == limit
            )
        }

        func hatBild(_ eintrag: String) -> Bool {
            guard let rang = Int(eintrag.dropFirst("titel-".count)) else { return false }
            return mitBild.contains(rang)
        }
    }

    /// Kleiner Halter, damit die Closures den Zählstand teilen.
    private final class Box: @unchecked Sendable {
        var katalog: Katalog
        init(_ katalog: Katalog) { self.katalog = katalog }
    }

    private func sammle(
        _ katalog: Katalog, poolTarget: Int = HeroSlideSelection.poolTarget,
        pageSize: Int = HeroSlideSelection.pageSize, maxPages: Int = HeroSlideSelection.maxPages
    ) async -> (topf: [String], seiten: Int) {
        let box = Box(katalog)
        let topf = await HeroSlideSelection.collectNewest(
            page: { offset, limit in box.katalog.seite(offset: offset, limit: limit) },
            keep: { kandidaten, bedarf, bekannt in
                Array(
                    kandidaten.filter { box.katalog.hatBild($0) && !bekannt.contains($0) }
                        .prefix(bedarf)
                )
            },
            identity: { $0 },
            poolTarget: poolTarget, pageSize: pageSize, maxPages: maxPages,
            isCancelled: { false }
        )
        return (topf, box.katalog.gelesenSeiten)
    }

    /// **Die Kernzusage: Der Topf enthält die NEUESTEN Träger, keine aus der Mitte des Katalogs.**
    @Test func thePoolHoldsTheNewestEntriesOnly() async {
        // Dreihundert Titel, Szenenbilder auf den ersten dreißig Rängen.
        let katalog = Katalog(anzahl: 300, mitBild: Set(0..<30))
        let (topf, _) = await sammle(katalog)
        #expect(topf.count == HeroSlideSelection.poolTarget)
        #expect(topf == (0..<HeroSlideSelection.poolTarget).map { "titel-\($0)" })
    }

    /// **Reicht es vorn nicht, wird weitergelesen** (Nutzerentscheid 2026-08-11): Eine volle Bühne
    /// hat Vorrang; bei einer bilderarmen Kategorie rutschen ältere Titel mit.
    @Test func aSparseCategoryIsFilledFromFurtherBack() async {
        // Nur drei Träger unter den ersten sechzig, weitere ab Rang 100.
        let katalog = Katalog(anzahl: 300, mitBild: Set([0, 1, 2]).union(100..<140))
        let (topf, _) = await sammle(katalog)
        #expect(topf.count == HeroSlideSelection.poolTarget)
        #expect(Array(topf.prefix(3)) == ["titel-0", "titel-1", "titel-2"])
        #expect(topf[3] == "titel-100", "Nach den vorderen Trägern muss es hinten weitergehen.")
    }

    /// **Der Deckel hält** (Regel 7): Eine Kategorie ohne Bilder vorn blockiert den Start nicht.
    @Test func theReadBudgetIsCapped() async {
        let katalog = Katalog(anzahl: 5000, mitBild: Set(4000..<4100))
        let (topf, seiten) = await sammle(katalog)
        #expect(seiten == HeroSlideSelection.maxPages)
        #expect(topf.isEmpty, "Jenseits des Budgets darf nichts mehr gelesen werden.")
    }

    /// Ist der Topf voll, wird keine Seite mehr angefasst.
    @Test func collectingStopsAsSoonAsThePoolIsFull() async {
        let katalog = Katalog(anzahl: 5000, mitBild: Set(0..<5000))
        let (topf, seiten) = await sammle(katalog)
        #expect(topf.count == HeroSlideSelection.poolTarget)
        #expect(seiten == 1, "Eine Seite trägt bereits genug Kandidaten.")
    }

    /// **Eine kürzere Seite heißt Katalogende** — weiterzulesen kostete eine Abfrage für nichts.
    @Test func aShortPageEndsTheRun() async {
        let katalog = Katalog(anzahl: 20, mitBild: Set([0, 1]))
        let (topf, seiten) = await sammle(katalog)
        #expect(topf == ["titel-0", "titel-1"])
        #expect(seiten == 1)
    }

    /// Derselbe Titel über zwei Seiten hinweg zählt einmal.
    @Test func duplicatesAcrossPagesAppearOnce() async {
        let box = Box(Katalog(anzahl: 0, mitBild: []))
        let topf = await HeroSlideSelection.collectNewest(
            page: { offset, _ in
                HeroSlideSelection.CandidatePage(
                    elements: offset == 0 ? ["a", "b"] : ["b", "c"], hasMore: offset < 2
                )
            },
            keep: { kandidaten, bedarf, bekannt in
                Array(kandidaten.filter { !bekannt.contains($0) }.prefix(bedarf))
            },
            identity: { $0 },
            poolTarget: 10, pageSize: 2, maxPages: 3,
            isCancelled: { false }
        )
        _ = box
        #expect(topf == ["a", "b", "c"])
    }

    /// **Die Abwechslung kommt aus dem Ziehen, nicht aus dem Sammeln.** Derselbe Topf, zwei
    /// Sitzungen: verschiedene Auswahl — und bei gleichem Seed immer dieselbe.
    @Test func theSessionSeedRotatesWithinTheSamePool() {
        let topf = (0..<HeroSlideSelection.poolTarget).map { "titel-\($0)" }
        let ersteSitzung = HeroSlideSelection.pick(candidates: topf, seed: 11, limit: 6)
        let zweiteSitzung = HeroSlideSelection.pick(candidates: topf, seed: 12, limit: 6)
        #expect(ersteSitzung != zweiteSitzung)
        #expect(HeroSlideSelection.pick(candidates: topf, seed: 11, limit: 6) == ersteSitzung)
        // Und beide bleiben INNERHALB des Topfes — die Bühne kann nicht mehr im Katalog verrutschen.
        #expect(Set(ersteSitzung).isSubset(of: Set(topf)))
        #expect(Set(zweiteSitzung).isSubset(of: Set(topf)))
    }

    /// **Ein kleineres Ziel sammelt LÜCKENLOS von vorn (PR #334).**
    ///
    /// Beim Anwärmen mit kaltem Cache holt die Bühne nur sechs Bilder statt vierundzwanzig, weil
    /// jedes einen Netzzugriff kostet. Dieses kleinere Ziel gehört an den Kollektor, nicht an die
    /// einzelne Seite: Sechs Treffer JE SEITE zu holen, während der Kollektor auf vierundzwanzig
    /// wartet, überspringt die Ränge 6 bis 59 und sammelt 0–5, 60–65, 120–125 … — genau der
    /// Fehler, den B-706 beseitigt, nur in klein.
    @Test func aSmallerTargetStillCollectsContiguouslyFromTheFront() async {
        let katalog = Katalog(anzahl: 300, mitBild: Set(0..<300))
        let (topf, seiten) = await sammle(katalog, poolTarget: HeroSlideSelection.slideLimit)
        #expect(topf == (0..<HeroSlideSelection.slideLimit).map { "titel-\($0)" })
        #expect(seiten == 1)
    }

    /// **Das Katalogende meldet der Lieferant (PR #334).**
    ///
    /// Zwischen Datenbankseite und den hier ankommenden Einträgen liegt eine Aufbereitung, die
    /// Zeilen verwerfen darf. Aus „weniger als angefordert" auf das Ende zu schliessen hielte eine
    /// lückenhafte Kategorie fälschlich für zu Ende und liesse die Bühne halb leer.
    @Test func aThinnedOutPageIsNotTheEndOfTheCatalog() async {
        // Jede Seite liefert nach dem Aufbereiten nur zwei Einträge, obwohl die Datenbank eine
        // volle Seite hatte — erst die vierte Seite ist wirklich die letzte.
        let topf = await HeroSlideSelection.collectNewest(
            page: { offset, _ in
                HeroSlideSelection.CandidatePage(
                    elements: ["a\(offset)", "b\(offset)"], hasMore: offset < 30
                )
            },
            keep: { kandidaten, bedarf, bekannt in
                Array(kandidaten.filter { !bekannt.contains($0) }.prefix(bedarf))
            },
            identity: { $0 },
            poolTarget: 24, pageSize: 10, maxPages: 5,
            isCancelled: { false }
        )
        #expect(
            topf.count == 8,
            "Nach der ausgedünnten ersten Seite wurde nicht weitergelesen."
        )
    }

    /// **Ein Doppelgänger an der Seitengrenze darf den letzten Platz nicht blockieren.**
    ///
    /// Liegt ein Titel schon im Topf und ist nur noch ein Platz frei, gab die alte Fassung genau
    /// ihn zurück, verwarf ihn als Dublette — und hakte die Seite ab, obwohl darunter noch
    /// brauchbare, neuere Titel standen.
    @Test func aDuplicateAtThePageBoundaryDoesNotBlockTheLastSlot() async {
        let topf = await HeroSlideSelection.collectNewest(
            page: { offset, _ in
                HeroSlideSelection.CandidatePage(
                    elements: offset == 0 ? ["a", "b"] : ["b", "c"], hasMore: offset < 2
                )
            },
            keep: { kandidaten, bedarf, bekannt in
                Array(kandidaten.filter { !bekannt.contains($0) }.prefix(bedarf))
            },
            identity: { $0 },
            poolTarget: 3, pageSize: 2, maxPages: 3,
            isCancelled: { false }
        )
        #expect(topf == ["a", "b", "c"], "Die Dublette hat den letzten Platz verbraucht.")
    }

    /// B-809: Logos dürfen Backdrop-Titel auf späteren Seiten nicht verdrängen.
    @Test func preferringPrimaryFillsBackdropsBeforeProviderOnly() async {
        // Seite 0: viele Logo-Titel, wenige Backdrops. Seite 1: weitere Backdrops.
        // Ohne Zwei-Pass würde der Topf mit Logos von Seite 0 voll und Seite 1 nie lesen.
        let topf = await HeroSlideSelection.collectNewestPreferringPrimary(
            page: { offset, _ in
                if offset == 0 {
                    return HeroSlideSelection.CandidatePage(
                        elements: ["logo-1", "logo-2", "logo-3", "bd-1", "logo-4"],
                        hasMore: true
                    )
                }
                return HeroSlideSelection.CandidatePage(
                    elements: ["bd-2", "bd-3", "logo-5"],
                    hasMore: false
                )
            },
            primaryKeep: { kandidaten, bedarf, bekannt in
                Array(
                    kandidaten
                        .filter { $0.hasPrefix("bd-") && !bekannt.contains($0) }
                        .prefix(bedarf)
                )
            },
            secondaryKeep: { kandidaten, bedarf, bekannt in
                Array(
                    kandidaten
                        .filter { $0.hasPrefix("logo-") && !bekannt.contains($0) }
                        .prefix(bedarf)
                )
            },
            identity: { $0 },
            poolTarget: 4,
            pageSize: 5,
            maxPages: 3,
            isCancelled: { false }
        )
        #expect(topf.filter { $0.hasPrefix("bd-") }.count == 3)
        #expect(topf.count == 4)
        #expect(topf.contains("logo-1") || topf.contains("logo-2") || topf.contains("logo-3") || topf.contains("logo-4"))
    }
}

/// B-979: Die Favoriten werden vor Bildfilter und Deckel gemischt.
@Suite struct HeroSlideSelectionMixTests {
    @Test func mixedKeepsEveryElementOnceAndIsStablePerSeed() {
        let ids = (1...40).map { "id-\($0)" }
        let mixed = HeroSlideSelection.mixed(ids, identity: { $0 }, seed: 11)
        #expect(Set(mixed) == Set(ids))
        #expect(mixed.count == ids.count)
        #expect(mixed == HeroSlideSelection.mixed(ids, identity: { $0 }, seed: 11))
        #expect(mixed != ids)
    }

    @Test func mixedDropsDuplicateIdentities() {
        #expect(HeroSlideSelection.mixed(["a", "b", "a"], identity: { $0 }, seed: 3).count == 2)
        #expect(HeroSlideSelection.mixed([String](), identity: { $0 }, seed: 3).isEmpty)
    }

    /// Ohne Mischen vor dem Deckel erschiene der 40. Favorit nie; mit Mischen erreicht ihn der Topf
    /// (die ersten 24) bei irgendeinem Seed — und die Bühne (sechs) ebenfalls.
    @Test func mixingBeforeTheCapReachesFavoritesBeyondThePool() {
        let ids = (1...40).map { "id-\($0)" }
        var reachedPool = false
        var reachedStage = false
        for seed in UInt64(1)...200 {
            let mixed = HeroSlideSelection.mixed(ids, identity: { $0 }, seed: seed)
            if mixed.prefix(HeroSlideSelection.poolTarget).contains("id-40") { reachedPool = true }
            let picked = HeroSlideSelection.pick(
                candidates: Array(mixed.prefix(HeroSlideSelection.poolTarget)),
                seed: seed, limit: HeroSlideSelection.slideLimit
            )
            if picked.contains("id-40") { reachedStage = true }
        }
        #expect(reachedPool)
        #expect(reachedStage)
    }
}
