import Foundation
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-972: Ein neuer Aufbau der Startseite behält Bilder und Wertungen der Karten, die man gerade sieht.
@MainActor
@Suite struct HomeCardHoldsHostedTests {
    private static let quelle = UUID()
    private static let cover = "https://anbieter.example/cover.png"
    private static let tmdb = "https://image.tmdb.org/t/p/w500/tmdb.jpg"

    private func startkarte(_ id: String = "k", poster: String?, rating: String? = nil, backdrop: String? = nil) -> HomeCard {
        let kanal = CachedChannel(streamID: id, name: "The Matrix", logoURL: nil, kind: .vod, sourceID: Self.quelle)
        var item = CatalogItemMapping.catalogItem(for: kanal, sourceName: "Quelle", posterURL: poster)
        item.backdropURLString = backdrop
        return HomeCard(id: id, target: .channel(kanal), item: item, ratingText: rating)
    }

    private func reihen(_ karten: HomeCard..., id: String = HomeRail.favoritesRailID) -> HomeRailData {
        HomeRailData(homeRails: [HomeRail(id: id, label: "Reihe", cards: karten, header: nil)])
    }

    @Test func aRebuildKeepsShownImagesAndFillsEmptyOnes() {
        let alt = reihen(startkarte(poster: Self.cover, rating: "5,1"), startkarte("leer", poster: nil))
        let neu = reihen(
            startkarte(poster: Self.tmdb, rating: "7,4"), startkarte("leer", poster: Self.tmdb, rating: "7,4"),
            startkarte("neu", poster: Self.tmdb)
        )

        let gezeigt = neu.keepingShown(from: alt) { _ in false }.homeRails[0].cards

        #expect(gezeigt.map(\.item.posterURLString) == [Self.cover, Self.tmdb, Self.tmdb])
        #expect(gezeigt.map(\.ratingText) == ["5,1", "7,4", nil])
    }

    @Test func aRebuildReplacesADeadImageAndIgnoresOtherRails() {
        let neu = reihen(startkarte(poster: Self.tmdb))
        let tot = neu.keepingShown(from: reihen(startkarte(poster: Self.cover))) { $0 == Self.cover }
        #expect(tot.homeRails[0].cards[0].item.posterURLString == Self.tmdb)

        let andere = neu.keepingShown(from: reihen(startkarte(poster: Self.cover), id: "andere")) { _ in false }
        #expect(andere.homeRails[0].cards[0].item.posterURLString == Self.tmdb)
    }

    /// Weiterschauen: Ein spätes Szenenbild schiebt sich nicht vor das gezeigte Plakat, geht aber nicht verloren.
    @Test func aHeldContinueCardReturnsToItsNewBaseOnceHidden() {
        let neu = reihen(startkarte(poster: Self.tmdb, backdrop: "https://bild.example/szene.jpg"), id: HomeRail.continueRailID)
        var karte = neu.keepingShown(from: reihen(startkarte(poster: Self.cover), id: HomeRail.continueRailID)) { _ in false }
            .homeRails[0].cards[0]
        #expect(karte.item.backdropURLString == nil)
        #expect(karte.item.posterURLString == Self.cover)

        karte = ContinueEpisodeArtworkPlan.attaching(nil, to: karte)
        #expect(karte.item.backdropURLString == "https://bild.example/szene.jpg")
        #expect(karte.item.posterURLString == Self.tmdb)
    }

    // MARK: - Wann gehalten wird

    /// Alle neun Wechsel: Sicht hält, Abdeckung ändert nichts, Verschwinden lässt los und übernimmt. Der Wechsel von
    /// „überdeckt“ nach „weg“ zählt ausdrücklich dazu (Hintergrund unter dem offenen Player).
    @Test(arguments: HomeCardSight.allCases, HomeCardSight.allCases)
    func everyChangeOfSightHasOneOutcome(from: HomeCardSight, to: HomeCardSight) {
        var halten = HomeCardHold()
        _ = halten.changed(to: from)
        let vorher = halten.isHolding
        let uebernimmt = halten.changed(to: to)

        #expect(uebernimmt == (to == .gone))
        #expect(halten.isHolding == (to == .inSight || (to == .covered && vorher)))
    }

    /// Der Player schiebt sich darüber: gehalten, bis er ganz darüberliegt; vorher geschlossen bleibt alles stehen.
    @Test func aCoverReleasesOnlyOnceItHasSettled() {
        var halten = HomeCardHold()
        _ = halten.changed(to: .inSight)
        _ = halten.changed(to: .covered)
        #expect(halten.isHolding)
        _ = halten.changed(to: .inSight)
        #expect(halten.isHolding)

        _ = halten.changed(to: .covered)
        halten.coverSettled()
        #expect(!halten.isHolding)
    }

    @Test func theBackgroundCountsAsGoneEvenUnderACover() {
        #expect(HomeCardSight(isAppeared: true, isInBackground: true, isCovered: true) == .gone)
        #expect(HomeCardSight(isAppeared: false, isInBackground: false, isCovered: true) == .gone)
        #expect(HomeCardSight(isAppeared: true, isInBackground: false, isCovered: true) == .covered)
        #expect(HomeCardSight(isAppeared: true, isInBackground: false, isCovered: false) == .inSight)
    }
}

/// **Folgenlisten der Weiterschauen-Serien vorladen** (B-1000): wer geholt wird, wie oft, wann der Durchgang endet, dass
/// eine überholte Antwort nicht gespeichert wird und dass app-weit nur ein Abruf zur Zeit läuft.
@Suite @MainActor struct ContinueEpisodeListPrefetchHostedTests {
    private let sourceID = UUID()

    /// Protokoll der Abrufe und Speicherungen; als Klasse, weil überlappende Durchgänge es gemeinsam schreiben.
    @MainActor final class Recorder {
        var events: [String] = []
        var stored: Set<String> = []
        var gate: CheckedContinuation<Void, Never>?
    }

    private func card(id: String, sourceID: UUID? = nil) -> HomeCard {
        let progress = WatchProgress(
            streamID: id, sourceID: sourceID ?? self.sourceID, kind: .series, episodeSeriesTitle: "Serie"
        )
        let item = CatalogItem(
            title: "Serie", year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black
        )
        return HomeCard(id: id, target: .episode(progress), item: item)
    }

    private func rail(_ cards: [HomeCard]) -> [HomeRail] {
        [HomeRail(id: HomeRail.continueRailID, label: "Reihe", cards: cards, header: nil)]
    }

    private func artwork(series: [String], found: Bool) -> ContinueEpisodeArtwork {
        ContinueEpisodeArtwork.resolved(
            candidates: series.map { .init(seriesID: $0, coverURL: "https://provider.example/\($0).jpg") },
            stored: found ? StoredEpisodeImage(seriesID: series[0], imageURL: "https://provider.example/f.jpg") : nil
        )
    }

    private func target(_ cardID: String, _ series: [String]) -> ContinueEpisodeListPrefetchPlan.Target {
        .init(cardID: cardID, sourceID: sourceID, seriesIDs: series)
    }

    /// Ein Durchgang mit Protokoll: Abruf liefert die Serienkennung (oder `nil` bei `failing`), Speichern merkt sie.
    private func run(
        _ targets: [ContinueEpisodeListPrefetchPlan.Target], ledger: ContinueEpisodeListPrefetchLedger,
        recorder: Recorder, failing: Bool = false, holdFetch: Bool = false, mayContinue: @escaping () -> Bool = { true }
    ) async -> Int {
        await ContinueEpisodeListPrefetchPlan.run(
            targets, ledger: ledger, steps: .init(
            hasStoredList: { _, series in recorder.stored.contains(series) },
            fetch: { _, series -> String? in
                recorder.events.append("abruf \(series)")
                if holdFetch { await withCheckedContinuation { recorder.gate = $0 } }
                recorder.events.append("antwort \(series)")
                return failing ? nil : series
            },
            store: { payload, _, _ in
                recorder.events.append("speichern \(payload)")
                recorder.stored.insert(payload)
                return true
            }),
            mayContinue: mayContinue
        )
    }

    /// Nur Xtream-Karten, deren Folge in keiner gespeicherten Liste steht und deren Serie im Katalog steht.
    @Test func targetsAreOnlyUnresolvedXtreamCardsWithCatalogSeries() {
        let m3uSource = UUID()
        let known: [String: ContinueEpisodeArtwork] = [
            "offen": artwork(series: ["s1", "s2"], found: false),
            "gefunden": artwork(series: ["s3"], found: true),
            "ohne-katalog": ContinueEpisodeArtwork.resolved(candidates: [], stored: nil),
            "m3u": artwork(series: ["s4"], found: false)
        ]
        let cards = [
            card(id: "offen"), card(id: "gefunden"), card(id: "ohne-katalog"), card(id: "unbekannt"),
            card(id: "m3u", sourceID: m3uSource)
        ]
        let targets = ContinueEpisodeListPrefetchPlan.targets(
            for: rail(cards), known: known, isXtream: { $0 != m3uSource }
        )
        #expect(targets == [target("offen", ["s1", "s2"])])
    }

    /// Je Karte höchstens ein Abruf, und zwar die erste Fassung ohne gespeicherte Liste.
    @Test func fetchesFirstSeriesWithoutStoredListOncePerCard() async {
        let recorder = Recorder()
        recorder.stored = ["s1"]
        let accepted = await run(
            [target("a", ["s1", "s2", "s3"]), target("b", ["s4"])],
            ledger: ContinueEpisodeListPrefetchLedger(), recorder: recorder
        )
        #expect(recorder.events.filter { $0.hasPrefix("abruf") } == ["abruf s2", "abruf s4"])
        #expect(accepted == 2)
    }

    /// Ein Fehler speichert nichts, verbraucht aber den Versuch: Der nächste Aufbau holt dieselbe Fassung nicht noch einmal,
    /// sondern die nächste.
    @Test func aFailedAttemptIsNotRepeatedWithinTheLaunch() async {
        let ledger = ContinueEpisodeListPrefetchLedger()
        let recorder = Recorder()
        let first = await run([target("a", ["s1", "s2"])], ledger: ledger, recorder: recorder, failing: true)
        let second = await run([target("a", ["s1", "s2"])], ledger: ledger, recorder: recorder, failing: true)
        #expect(first == 0 && second == 0)
        #expect(recorder.events.filter { $0.hasPrefix("abruf") } == ["abruf s1", "abruf s2"])
        #expect(!recorder.events.contains { $0.hasPrefix("speichern") })
    }

    /// Das Budget gilt für den ganzen App-Start, über Aufbauten hinweg.
    @Test func theLaunchBudgetCapsFetchesAcrossRebuilds() async {
        let ledger = ContinueEpisodeListPrefetchLedger(limit: 3)
        let recorder = Recorder()
        let targets = (1...5).map { target("k\($0)", ["s\($0)"]) }
        for _ in 0..<2 { _ = await run(targets, ledger: ledger, recorder: recorder, failing: true) }
        #expect(recorder.events.filter { $0.hasPrefix("abruf") }.count == 3)
        #expect(ContinueEpisodeListPrefetchLedger.perLaunchLimit == 10)
    }

    /// Endet der Aufbau vor einem Abruf, startet keiner, und kein Versuch wird verbraucht.
    @Test func noFetchStartsOnceTheBuildIsNoLongerCurrent() async {
        let ledger = ContinueEpisodeListPrefetchLedger()
        let recorder = Recorder()
        var current = true
        _ = await ContinueEpisodeListPrefetchPlan.run(
            [target("a", ["s1"]), target("b", ["s2"])], ledger: ledger, steps: .init(
            hasStoredList: { _, _ in false },
            fetch: { _, series -> String? in recorder.events.append("abruf \(series)"); return series },
            store: { _, _, _ in current = false; return true }),
            mayContinue: { current }
        )
        #expect(recorder.events == ["abruf s1"])
        #expect(!ledger.wasAttempted(.init(sourceID: sourceID, seriesID: "s2")))
    }

    /// **Wirkstelle Speichern**: Wird der Aufbau überholt, während die Antwort unterwegs ist, wird sie
    /// verworfen — der Speicher sieht sie nie.
    @Test func aResponseForASupersededBuildIsNotStored() async {
        let recorder = Recorder()
        var current = true
        let accepted = await ContinueEpisodeListPrefetchPlan.run(
            [target("a", ["s1"])], ledger: ContinueEpisodeListPrefetchLedger(), steps: .init(
            hasStoredList: { _, _ in false },
            fetch: { _, series -> String? in current = false; return series },
            store: { payload, _, _ in recorder.stored.insert(payload); return true }),
            mayContinue: { current }
        )
        #expect(accepted == 0)
        #expect(recorder.stored.isEmpty)
    }

    /// **Ein Abruf zur Zeit, app-weit**: Ein zweiter Durchgang (anderes Fenster, überlappender Aufbau) beginnt
    /// seinen Abruf erst, wenn der erste zurück und gespeichert ist.
    @Test func overlappingRunsFetchOneAtATime() async {
        let ledger = ContinueEpisodeListPrefetchLedger()
        let recorder = Recorder()
        let first = Task { await run([target("a", ["s1"])], ledger: ledger, recorder: recorder, holdFetch: true) }
        while recorder.gate == nil { await Task.yield() }
        let second = Task { await run([target("b", ["s2"])], ledger: ledger, recorder: recorder) }
        while ledger.waitingCount < 1 { await Task.yield() }
        #expect(recorder.events == ["abruf s1"], "Der zweite Durchgang steht in der Warteschlange.")

        recorder.gate?.resume()
        _ = await first.value
        _ = await second.value
        #expect(recorder.events == ["abruf s1", "antwort s1", "speichern s1", "abruf s2", "antwort s2", "speichern s2"])
    }

    /// Ein wartender Durchgang prüft nach dem Warten neu: Hat der erste dieselbe Fassung inzwischen gespeichert, ruft er sie
    /// nicht noch einmal ab.
    @Test func aWaitingRunSkipsASeriesTheFirstRunJustStored() async {
        let ledger = ContinueEpisodeListPrefetchLedger()
        let recorder = Recorder()
        let first = Task { await run([target("a", ["s1"])], ledger: ledger, recorder: recorder, holdFetch: true) }
        while recorder.gate == nil { await Task.yield() }
        let second = Task { await run([target("a", ["s1"])], ledger: ledger, recorder: recorder) }
        while ledger.waitingCount < 1 { await Task.yield() }
        recorder.gate?.resume()
        _ = await first.value
        let secondAccepted = await second.value
        #expect(secondAccepted == 0)
        #expect(recorder.events.filter { $0.hasPrefix("abruf") } == ["abruf s1"])
    }

    /// Ein eingereihter Durchgang, dessen Aufbau inzwischen überholt ist, bekommt den Platz, ruft nichts ab, verbraucht keinen
    /// Versuch und gibt den Platz an den nächsten gültigen Durchgang weiter.
    @Test func aSupersededWaiterPassesTheSlotOnWithoutFetching() async {
        let ledger = ContinueEpisodeListPrefetchLedger()
        let recorder = Recorder()
        let first = Task { await run([target("a", ["s1"])], ledger: ledger, recorder: recorder, holdFetch: true) }
        while recorder.gate == nil { await Task.yield() }
        let superseded = Task {
            await run([target("b", ["s2"])], ledger: ledger, recorder: recorder, mayContinue: { false })
        }
        while ledger.waitingCount < 1 { await Task.yield() }
        let third = Task { await run([target("c", ["s3"])], ledger: ledger, recorder: recorder) }
        while ledger.waitingCount < 2 { await Task.yield() }

        recorder.gate?.resume()
        _ = await first.value
        #expect(await superseded.value == 0)
        _ = await third.value
        #expect(recorder.events.filter { $0.hasPrefix("abruf") } == ["abruf s1", "abruf s3"])
        #expect(!ledger.wasAttempted(.init(sourceID: sourceID, seriesID: "s2")))
        #expect(ledger.waitingCount == 0)
    }
}
