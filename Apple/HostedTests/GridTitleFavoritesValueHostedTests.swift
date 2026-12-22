import Foundation
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-8a-1 (Plan §30.r.5.1 „Raster“, §30.r.10 VR2, VR4 und die Bestandstests RS5 bis RS7, RS14b, RS15): die Werte hinter den
/// Raster-Abzeichen auf dem Lesevertrag. Alle Fixtures sind erfunden; Ordnung nur über Zähler und Werte, nie über Wartezeiten.
@MainActor
// Eine Suite, weil die privaten Hilfsfunktionen zusammengehören.
// swiftlint:disable:next type_body_length
@Suite struct GridTitleFavoritesValueHostedTests {
    private struct Failure: Error {}

    private let source = UUID()
    private let mode = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
    private let open = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 0)
    private let closed = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
    private let lockedA = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0)
    private let lockedB = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 1)

    private func identity(_ key: String) -> TitleListIdentity { TitleListIdentity(sourceID: source, kind: .vod, titleKey: key)! }
    private func form(_ key: String) -> GridFormIdentity { GridFormIdentity(identity: identity(key), form: .stream) }
    private func hidden(_ name: String) -> HiddenGroupKey { HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: name) }
    private func signature(epoch: Int = 1, offsets: [Int] = [0]) -> GridLoadedSignature {
        GridLoadedSignature(epoch: epoch, count: offsets.count, absoluteOffsets: offsets)
    }
    private func cards(_ ids: [String]) -> GridCards { GridCards(streams: ids.map { .init(streamID: $0, storedTitleKey: nil) }, directories: []) }

    private func basis(
        gate: TitleGroupingReleaseGate.Snapshot? = nil, lock: Int = 0, catalog: Int = 0, grouping: Bool = true
    ) -> TitleFavoriteBasis {
        TitleFavoriteBasis(
            sourceID: source, kind: .vod,
            trigger: grouping ? TitleListTrigger(mode: mode, lockRevision: lock, catalogEpoch: catalog, catalogGeneration: 0) : nil,
            writeGate: gate ?? open
        )
    }

    private func makeRun(
        basis: TitleFavoriteBasis? = nil, favorites: [String] = [], tick: Int = 0, loaded: GridLoadedSignature? = nil, reload: Int = 0,
        epoch: ContentLockEpoch = .off
    ) -> GridTitleFavoritesRun {
        GridTitleFavoritesRun(
            basis: basis ?? self.basis(),
            extra: GridRunExtra(favorites: favorites, hiddenTick: tick, loaded: loaded ?? signature(), reload: reload), lockEpoch: epoch
        )
    }

    /// Eine Lesung: gebündelt mit Stand (Generation, Marke) oder ungebündelt; Titel und Kennungen der Stream-Karten.
    private func reading(
        bundled: Bool = true, titles: [String] = [], streams: [String: String] = [:], generation: UUID? = nil,
        mark: Set<HiddenGroupKey> = [], gone: TitleFavoriteGroupReading.Gone = .included
    ) -> TitleFavoriteGroupReading {
        let star = TitleStarMode(mode: mode, writeGate: open)
        let stand = bundled ? TitleFavoriteStand(sourceID: source, kind: .vod, generation: generation, hiddenMark: mark) : nil
        return TitleFavoriteGroupReading(
            star: star, stand: stand,
            listing: bundled
                ? .bundled(entries: [], channels: [], series: [], generation: generation, hiddenMark: mark)
                : .unbundled(rows: [], channels: [], series: []),
            rowIdentities: [:], representatives: [:], titles: bundled ? Set(titles.map(form)) : [],
            cardIdentities: bundled ? TitleListAnchors.CardIdentities(byStream: streams.mapValues(identity), byDirectory: [:]) : nil,
            gone: bundled ? gone : .notRead
        )
    }

    /// Die Hände mit festen Größen „von jetzt“ und einem Zähler der Anfragen.
    private final class Probe { var requests: [TitleFavoriteGroupRequest] = [] }

    private func hands(
        _ probe: Probe, answers: [Result<TitleFavoriteGroupReading, any Error>], now: GridTitleFavoritesRun? = nil,
        nowEpoch: ContentLockEpoch = .off, mark: Set<HiddenGroupKey>? = []
    ) -> GridTitleFavorites.Hands {
        var queue = answers
        let target = now ?? makeRun()
        return GridTitleFavorites.Hands(
            read: { request in
                probe.requests.append(request)
                return queue.isEmpty ? answers.last! : queue.removeFirst()
            },
            now: { TitleFavoriteSettle.Now(key: { target.key }, lockEpoch: { nowEpoch }, mark: { mark }) }
        )
    }

    private func go(
        _ run: GridTitleFavoritesRun? = nil, cards: GridCards, held: TitleFavoriteHeld<GridCardsKey, GridCardIdentities>? = nil,
        retry: TitleFavoriteRetry<GridSubject> = .init(), hands: GridTitleFavorites.Hands
    ) async -> GridTitleFavorites.Finished {
        await GridTitleFavorites.run(run ?? makeRun(), cards: cards, held: held, retry: retry, hands: hands)
    }

    /// Ein Zustand aus einem übernommenen Lauf.
    private func adopted(_ finished: GridTitleFavorites.Finished) -> GridTitleFavoritesState? {
        guard case .adopted(let titles, let cards) = finished.outcome else { return nil }
        return GridTitleFavoritesState(titles: titles, cards: cards, retry: finished.retry)
    }

    private func isDiscarded(_ finished: GridTitleFavorites.Finished, _ reason: TitleFavoriteSettle.Discard) -> Bool {
        if case .discarded(let found) = finished.outcome { return found == reason }
        return false
    }

    private func isBasis(_ finished: GridTitleFavorites.Finished) -> Bool {
        if case .basis = finished.outcome { return true }
        return false
    }

    // MARK: - Signatur der geladenen Karten (Plan §30.q.1 D)

    /// Anhängen, Voranstellen, Sprung und Zurücksetzen ändern je die Signatur; dieselben Karten nicht. Jedes Merkmal wirkt für sich.
    @Test func eachWayCardsChangeIsADifferentSignatureAndEveryFeatureMatters() {
        let base = signature(offsets: Array(100..<250))
        #expect(base == signature(offsets: Array(100..<250)))
        #expect(base != signature(offsets: Array(100..<400)), "Anhängen")
        #expect(base != signature(offsets: Array(0..<250)), "Voranstellen")
        #expect(base != signature(epoch: 2, offsets: Array(100..<250)), "Sprung: neue Epoche, auch bei gleichen Rändern")
        #expect(base != signature(epoch: 2, offsets: []), "Zurücksetzen")
        let edges = GridLoadedSignature(epoch: 1, count: 3, absoluteOffsets: [10, 11, 12])
        #expect(edges != GridLoadedSignature(epoch: 1, count: 4, absoluteOffsets: [10, 11, 12]), "Anzahl")
        #expect(edges != GridLoadedSignature(epoch: 1, count: 3, absoluteOffsets: [9, 11, 12]), "erster Offset")
        #expect(edges != GridLoadedSignature(epoch: 1, count: 3, absoluteOffsets: [10, 11, 13]), "letzter Offset")
    }

    /// RS14b/RS15: Eine neue Seite, ein neuer Katalogzähler, eine Ausblendung, ein Ladezähler, eine geänderte Favoritenzeile und der
    /// Torwechsel sind je ein anderer Lauf; die Titelmarken und Kennungen hängen nur an ihren eigenen Größen.
    @Test func everyReplacingSizeIsADifferentRunAndTheKeysAreOnlyAsWideAsTheirValue() {
        let base = makeRun(favorites: ["a"])
        #expect(base.key == makeRun(favorites: ["a"]).key)
        #expect(base.key != makeRun(favorites: ["a"], loaded: signature(offsets: [0, 1])).key, "neue Seite")
        #expect(base.key != makeRun(basis: basis(catalog: 1), favorites: ["a"]).key, "Katalogzähler")
        #expect(base.key != makeRun(favorites: ["b"]).key, "Favoriten-Signatur")
        #expect(base.key != makeRun(favorites: ["a"], tick: 1).key, "Ausblendung")
        #expect(base.key != makeRun(favorites: ["a"], reload: 1).key, "Ladezähler")
        #expect(base.key != makeRun(basis: basis(gate: .init(isOpen: true, generation: 1)), favorites: ["a"]).key, "Generation des Tores")
        #expect(base.titlesKey == makeRun(favorites: ["a"], loaded: signature(offsets: [0, 1]), reload: 1).titlesKey, "Seiten und Ladezähler nicht")
        #expect(base.titlesKey != makeRun(favorites: ["b"]).titlesKey)
        #expect(base.cardsKey == makeRun(favorites: ["b"]).cardsKey, "Kennungen hängen nicht an den Favoriten")
        #expect(base.cardsKey != makeRun(favorites: ["a"], tick: 1).cardsKey)
    }

    /// F-9: eine am Ort geänderte Kennung oder ein neues Datum ändert die Signatur.
    @Test func favoriteSignatureCoversKeyAndDate() {
        let row = FavoriteChannel(channelStreamID: "a", sourceID: source, kind: .vod)
        let before = GridTitleFavorites.signature(of: [row])
        row.addedAt = row.addedAt.addingTimeInterval(1)
        #expect(GridTitleFavorites.signature(of: [row]) != before, "Datum")
        row.titleKey = "t:neu"
        #expect(GridTitleFavorites.signature(of: [row]) != before, "Kennung am Ort")
    }

    // MARK: - Lauf: Übernahme nur über `settle`

    /// Ein Lauf übernimmt eine gültige Lesung und liest dabei die Titel **und** die Karten in **einer** Anfrage (Bedarf `.titles`).
    @Test func aRunReadsTitlesAndCardsInOneRequestAndAdopts() async throws {
        let probe = Probe()
        let finished = await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(reading(titles: ["t:1"], streams: ["a": "t:1"]))]))
        let state = try #require(adopted(finished))
        #expect(probe.requests.count == 1 && probe.requests.first?.demand == .titles)
        #expect(probe.requests.first?.cards?.streams.map(\.streamID) == ["a"])
        #expect(GridTitleFavorites.badge(card: .stream("a"), ownRow: false, state: state, now: makeRun()))
        #expect(!GridTitleFavorites.badge(card: .stream("zzz"), ownRow: false, state: state, now: makeRun()))
    }

    /// **VR2**: Ein später Fehler eines ersetzten Laufs setzt nichts und löscht keinen neueren Stand; ein Fehler des
    /// aktuellen Laufs ist die Basis. Rot: den Fehlerzweig vor `settle` setzen (`catch { return .basis }`), dann ist der Lauf `.basis`.
    @Test func vr2ALateFailureOfAReplacedRunSetsNothing() async {
        let probe = Probe()
        let newer = makeRun(favorites: ["neu"])
        let late = await go(cards: cards(["a"]), hands: hands(probe, answers: [.failure(Failure())], now: newer))
        #expect(isDiscarded(late, .replaced), "verspäteter Fehler eines ersetzten Laufs")
        let lateSuccess = await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(reading(titles: ["t:1"]))], now: newer))
        #expect(isDiscarded(lateSuccess, .replaced), "auch eine späte Lesung")
        let current = await go(cards: cards(["a"]), hands: hands(probe, answers: [.failure(Failure())]))
        #expect(isBasis(current), "aktueller Fehler: Basis")
        let cancelled = await go(cards: cards(["a"]), hands: hands(probe, answers: [.failure(CancellationError())]))
        #expect(isDiscarded(cancelled, .cancelled))
    }

    /// Ungebündelt (`stand == nil`), unlesbare Marke: Basis, nichts gehalten. Ein Gruppenfehler der entfernten Fassungen ist der gültige
    /// eigene Stand (E46) und wird übernommen.
    @Test func anUnbundledReadingAndAnUnreadableMarkAreTheBaseAndAGroupFailureIsAdopted() async {
        let probe = Probe()
        #expect(isBasis(await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(reading(bundled: false))]))))
        #expect(isBasis(await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(reading())], mark: nil))))
        let failed = await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(reading(titles: ["t:1"], gone: .failed(.budget)))]))
        #expect(adopted(failed) != nil)
    }

    /// Marke weicht ab: genau **eine** Wiederholung je fachlichem Auftrag, danach die Basis (der Ladezähler setzt die Grenze nicht zurück).
    @Test func aDeviatingMarkRetriesOncePerSubject() async {
        let probe = Probe()
        let deviating = reading(mark: [hidden("x")])
        let first = await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(deviating)]))
        guard case .retry = first.outcome else { Issue.record("erwartet: Wiederholung"); return }
        let second = await go(
            makeRun(reload: 1), cards: cards(["a"]), retry: first.retry, hands: hands(probe, answers: [.success(deviating)], now: makeRun(reload: 1))
        )
        #expect(isBasis(second), "dieselbe Marke, derselbe Auftrag: nach einer Wiederholung die Basis")
    }

    /// Sperre: Wird während der Lesung gesperrt oder wechselt die Sperre (A→B), ist der Lauf verworfen, ohne Nachfolger aus dem Lauf.
    @Test func lockingDuringTheReadingDiscardsTheRun() async {
        let probe = Probe()
        let run = makeRun(epoch: .off)
        let locked = await go(run, cards: cards(["a"]), hands: hands(probe, answers: [.success(reading(titles: ["t:1"]))], now: run, nowEpoch: lockedA))
        #expect(isDiscarded(locked, .lock))
        let changed = await go(
            makeRun(epoch: lockedA), cards: cards(["a"]),
            hands: hands(probe, answers: [.success(reading())], now: makeRun(epoch: lockedA), nowEpoch: lockedB)
        )
        #expect(isDiscarded(changed, .lock), "A→B")
    }

    /// **Schreib-Tor zu:** Der Lauf liest nichts und ist die Basis; die Anzeige einer Karte ohne eigene Zeile bleibt aus,
    /// auch mit Titelmarken, die unter offenem Tor gelesen wurden.
    @Test func aClosedWriteGateReadsNothingAndShowsNoStar() async throws {
        let probe = Probe()
        let shut = makeRun(basis: basis(gate: closed))
        #expect(isBasis(await go(shut, cards: cards(["a"]), hands: hands(probe, answers: [.success(reading())], now: shut))))
        #expect(probe.requests.isEmpty, "0 Leseaufrufe")
        let read = reading(titles: ["t:1"], streams: ["a": "t:1"])
        let state = try #require(adopted(await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(read)]))))
        #expect(GridTitleFavorites.badge(card: .stream("a"), ownRow: false, state: state, now: makeRun()))
        #expect(!GridTitleFavorites.badge(card: .stream("a"), ownRow: false, state: state, now: shut))
        #expect(GridTitleFavorites.badge(card: .stream("a"), ownRow: true, state: state, now: shut), "die eigene Zeile gilt immer")
    }

    // MARK: - Anzeige (RS5, RS6, RS7, VR4)

    private func shown(titles: [String] = ["t:1"], streams: [String: String] = ["a": "t:1"], generation: UUID? = nil) async throws -> GridTitleFavoritesState {
        let probe = Probe()
        let read = reading(titles: titles, streams: streams, generation: generation)
        return try #require(adopted(await go(cards: cards(Array(streams.keys)), hands: hands(probe, answers: [.success(read)]))))
    }

    private func badge(_ id: String, own: Bool = false, _ state: GridTitleFavoritesState, now: GridTitleFavoritesRun?) -> Bool {
        GridTitleFavorites.badge(card: .stream(id), ownRow: own, state: state, now: now)
    }

    /// RS5: Karte ohne Kennung: die eigene Zeile entscheidet. Karte mit Kennung: der Titel oder die eigene Zeile. Ohne Lesung: Basis.
    /// RS6: Eine Karte, deren Titel nicht unter den Favoriten steht, leuchtet nicht.
    @Test func rs5AndRs6ACardFollowsItsTitleOrItsOwnRow() async throws {
        let state = try await shown()
        let now = makeRun()
        #expect(badge("a", state, now: now), "Kennung t:1 steht unter den Titeln")
        #expect(!badge("zzz", state, now: now) && badge("zzz", own: true, state, now: now), "ohne Kennung: eigene Zeile")
        #expect(badge("zzz", own: true, GridTitleFavoritesState(), now: now) && !badge("zzz", GridTitleFavoritesState(), now: now), "ohne Lesung: Basis")
        let unstarred = try await shown(titles: [])
        #expect(!badge("a", unstarred, now: now) && badge("a", own: true, unstarred, now: now))
    }

    /// RS7 (Wert): Die Lesung gilt nur unter dem Schlüssel von jetzt: Sperrzähler (auch A→B→A), Katalogzähler, Schreib-Tor, Ausblendung,
    /// Quelle, ohne Betriebsart. **Jugendschutz zuerst:** Wird nach der Übernahme gesperrt, ist das Abzeichen weg, ohne Neulesung.
    @Test func rs7AReadingOnlyCountsUnderTheKeyAndTheLockEpochOfNow() async throws {
        let state = try await shown()
        #expect(badge("a", state, now: makeRun()))
        #expect(!badge("a", state, now: makeRun(basis: basis(lock: 2))), "Sperrzähler")
        #expect(!badge("a", state, now: makeRun(basis: basis(catalog: 1))), "Katalogzähler")
        #expect(!badge("a", state, now: makeRun(basis: basis(gate: .init(isOpen: true, generation: 1)))), "Generation des Schreib-Tors")
        #expect(!badge("a", state, now: makeRun(tick: 1)), "Ausblendung")
        #expect(!badge("a", state, now: makeRun(epoch: lockedA)), "gesperrt nach der Übernahme")
        #expect(!badge("a", state, now: nil), "ohne Betriebsart")
    }

    /// **VR4:** Die Favoriten-Signatur wechselt (Favorit an A entfernt): Die Schwester B fällt auf ihre eigene Zeile zurück, die Kennungen
    /// der Karten bleiben für den Folgelauf gültig und werden nicht erneut gelesen. Rot: `titlesKey` ohne die Favoriten-Signatur.
    @Test func vr4ChangedFavoritesDropTheSisterButKeepTheCardIdentities() async throws {
        let probe = Probe()
        let before = makeRun(favorites: ["a"])
        let read = reading(titles: ["t:1"], streams: ["a": "t:1", "b": "t:1"])
        let state = try #require(adopted(await go(before, cards: cards(["a", "b"]), hands: hands(probe, answers: [.success(read)], now: before))))
        #expect(badge("b", state, now: before))
        let after = makeRun(favorites: [])
        #expect(!badge("b", state, now: after), "alte Titelmarken zeigen die Schwester nicht weiter")
        #expect(badge("b", own: true, state, now: after))
        #expect(state.cards?.value(under: after.cardsKey, lockEpoch: .off) != nil, "die Kennungen bleiben")
        let more = hands(probe, answers: [.success(reading(streams: ["c": "t:3"]))], now: after)
        _ = await go(after, cards: cards(["a", "b", "c"]), held: state.cards, hands: more)
        #expect(probe.requests.last?.cards?.streams.map(\.streamID) == ["c"], "nur die neue Karte wird gelesen")
    }

    // MARK: - Gehaltene Kennungen

    /// Ein gehaltener Stand wirkt nur unter seinem Schlüssel und seiner Epoche (je Größe einzeln); sonst liest der Lauf alle Karten.
    @Test func heldIdentitiesNeverOutliveTheirKeyOrEpoch() async throws {
        let state = try await shown(streams: ["a": "t:1"])
        let all = cards(["a", "b"])
        func requested(_ run: GridTitleFavoritesRun, held: Bool = true) async -> [String]? {
            let probe = Probe()
            let own = hands(probe, answers: [.success(reading())], now: run, nowEpoch: run.lockEpoch)
            _ = await go(run, cards: all, held: held ? state.cards : nil, hands: own)
            return probe.requests.first?.cards?.streams.map(\.streamID)
        }
        #expect(await requested(makeRun()) == ["b"], "gleicher Schlüssel: nur die fehlende Karte")
        #expect(await requested(makeRun(), held: false) == ["a", "b"])
        #expect(await requested(makeRun(basis: basis(lock: 1))) == ["a", "b"], "Sperrzähler")
        #expect(await requested(makeRun(basis: basis(catalog: 1))) == ["a", "b"], "Katalogzähler")
        #expect(await requested(makeRun(basis: basis(gate: .init(isOpen: true, generation: 1)))) == ["a", "b"], "Schreib-Tor")
        #expect(await requested(makeRun(tick: 1)) == ["a", "b"], "Ausblendung")
        #expect(await requested(makeRun(epoch: lockedA)) == ["a", "b"], "Sperr-Epoche")
    }

    /// Eine Lesung eines anderen Standes (Generation oder Marke) wird nie zum Gehaltenen gemischt: Der Lauf liest einmal **alle** Karten neu
    /// und hält danach nur Kennungen dieses einen Standes. Die Titel kommen immer aus der neuen Lesung.
    @Test func aReadingOfAnotherStandRereadsEverythingOnce() async throws {
        let generation = UUID()
        let state = try await shown(streams: ["a": "t:1"], generation: generation)
        let probe = Probe()
        let answers: [Result<TitleFavoriteGroupReading, any Error>] = [
            .success(reading(titles: ["t:2"], streams: ["b": "t:2"], generation: UUID())),
            .success(reading(titles: ["t:1", "t:2"], streams: ["a": "t:1", "b": "t:2"], generation: UUID()))
        ]
        let finished = await go(cards: cards(["a", "b"]), held: state.cards, hands: hands(probe, answers: answers))
        #expect(probe.requests.map { $0.cards?.streams.count } == [1, 2], "erst die fehlende Karte, dann alle")
        let next = try #require(adopted(finished))
        #expect(badge("a", next, now: makeRun()) && badge("b", next, now: makeRun()))
    }

    // MARK: - Fehlerklasse: Ein vorübergehend fehlender Wert wird nie dauerhaft gemerkt

    private func identity(of id: String, in state: GridTitleFavoritesState) -> TitleListIdentity? {
        state.cards?.value(under: makeRun().cardsKey, lockEpoch: .off)?.byStream[id]
    }

    /// Weg „inkrementelle Sammlung“ und „Heilung“: Eine Kartenform ohne Kennung (Stempel fehlte) gilt nicht als gelesen; die nächste gültige Lesung
    /// im selben Stand trägt sie nach, und der Stern erscheint. Rot: Leerfälle als gelesen merken (`readStreams`).
    @Test func aCardWithoutAnIdentityIsAskedAgainAndHealsInTheSameStand() async throws {
        let generation = UUID()
        let probe = Probe()
        let first = reading(titles: ["t:1"], streams: [:], generation: generation)
        let state = try #require(adopted(await go(cards: cards(["a"]), hands: hands(probe, answers: [.success(first)]))))
        #expect(!badge("a", state, now: makeRun()), "ohne Kennung: Basis")
        let healed = reading(titles: ["t:1"], streams: ["a": "t:1"], generation: generation)
        let more = hands(probe, answers: [.success(healed)])
        let next = try #require(adopted(await go(cards: cards(["a", "b"]), held: state.cards, hands: more)))
        #expect(probe.requests.last?.cards?.streams.map(\.streamID) == ["a", "b"], "die Karte ohne Kennung wird erneut angefragt")
        #expect(badge("a", next, now: makeRun()))
    }

    /// Weg „Generation/Marke“: Gleiche Generation, aber frisch bestätigte neue Marke: Die Teilanfrage wird verworfen, der Lauf liest **alle**
    /// Karten; alte und neue Kennung unterscheiden sich, der Endzustand enthält ausschließlich Werte des neuen Standes.
    /// Rot: den Vergleich von Generation **und** Marke im Zusammenführen entfernen.
    @Test func aNewMarkAtTheSameGenerationRereadsAllAndKeepsOnlyTheNewStand() async throws {
        let generation = UUID()
        let state = try await shown(streams: ["a": "t:1"], generation: generation)
        let probe = Probe()
        let marked: Set<HiddenGroupKey> = [hidden("x")]
        let answers: [Result<TitleFavoriteGroupReading, any Error>] = [
            .success(reading(titles: ["t:2"], streams: ["b": "t:2"], generation: generation, mark: marked)),
            .success(reading(titles: ["t:9"], streams: ["a": "t:9"], generation: generation, mark: marked))
        ]
        let finished = await go(cards: cards(["a", "b"]), held: state.cards, hands: hands(probe, answers: answers, mark: marked))
        #expect(probe.requests.map { $0.cards?.streams.count } == [1, 2], "erst die fehlende Karte, nach dem Markenwechsel alle")
        let next = try #require(adopted(finished))
        #expect(identity(of: "a", in: next) == identity("t:9"), "die neue Kennung, nicht die alte")
        #expect(identity(of: "b", in: next) == nil, "die Kennung der verworfenen Teilanfrage gehört nicht zum neuen Stand")
        #expect(badge("a", next, now: makeRun()) && !badge("b", next, now: makeRun()))
    }

    /// Weg „erfolgreiche Teilübernahme“: Gleiche Generation und Marke: nur die fehlende Karte wird angefragt, alte und neue Kennungen bleiben
    /// auflösbar, die **Titelmarken kommen ausschließlich aus der neuen Lesung**. Rot: Titelmarken zum Gehaltenen mischen oder die alten
    /// Kennungen beim Zusammenführen verlieren.
    @Test func aPartialReadingKeepsOldIdentitiesAndTakesTheTitlesFromTheNewReading() async throws {
        let generation = UUID()
        let state = try await shown(titles: ["t:1"], streams: ["a": "t:1"], generation: generation)
        let probe = Probe()
        let more = hands(probe, answers: [.success(reading(titles: ["t:2"], streams: ["b": "t:2"], generation: generation))])
        let next = try #require(adopted(await go(cards: cards(["a", "b"]), held: state.cards, hands: more)))
        #expect(probe.requests.map { $0.cards?.streams.map(\.streamID) } == [["b"]], "nur die neue Karte")
        #expect(identity(of: "a", in: next) == identity("t:1") && identity(of: "b", in: next) == identity("t:2"))
        #expect(badge("b", next, now: makeRun()) && !badge("a", next, now: makeRun()), "alte Titelmarken werden nicht weiterverwendet")
    }

    /// Weg „Wiederholung, Fehler, Verwerfen“: Ein Lauf, der nichts übernimmt (Fehler, Wiederholung, ersetzt), ändert den gehaltenen Stand nicht
    /// und merkt nichts: Der nächste Lauf fragt dieselben Karten erneut an.
    @Test func aRunThatAdoptsNothingRemembersNothing() async throws {
        let state = try await shown(streams: ["a": "t:1"])
        let all = cards(["a", "b"])
        for answer in [Result<TitleFavoriteGroupReading, any Error>.failure(Failure()), .success(reading(mark: [hidden("x")]))] {
            let probe = Probe()
            let finished = await go(cards: all, held: state.cards, hands: hands(probe, answers: [answer]))
            #expect(adopted(finished) == nil)
            let again = Probe()
            _ = await go(cards: all, held: state.cards, hands: hands(again, answers: [.success(reading())]))
            #expect(again.requests.first?.cards?.streams.map(\.streamID) == ["b"], "der gehaltene Stand ist unverändert")
        }
    }
}
#endif
