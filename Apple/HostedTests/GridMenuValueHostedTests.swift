import Foundation
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-8b (Plan §30.q.7 RS5b, RS11 bis RS13, §30.q.3 D-6, D-7, D-8): die Entscheidung der Karte (Stern, Menütext und Menüaktion aus
/// **einer** Quelle) und der Menü-Tipp mit festen Händen. Alle Fixtures sind erfunden; Ordnung nur über Zähler und Werte, nie über Wartezeiten.
@MainActor
// Eine Suite, weil die privaten Hilfsfunktionen und die festen Hände zusammengehören.
// swiftlint:disable:next type_body_length
@Suite(.serialized) struct GridMenuValueHostedTests {
    private struct Failure: Error {}

    private let source = UUID()
    private let generation = UUID()
    private let mode = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
    private let open = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 0)

    private func identity(_ key: String) -> TitleListIdentity { TitleListIdentity(sourceID: source, kind: .vod, titleKey: key)! }
    private func form(_ key: String) -> GridFormIdentity { GridFormIdentity(identity: identity(key), form: .stream) }

    private func makeRun(favorites: [String] = [], lock: Int = 0, epoch: ContentLockEpoch = .off) -> GridTitleFavoritesRun {
        let basis = TitleFavoriteBasis(
            sourceID: source, kind: .vod,
            trigger: TitleListTrigger(mode: mode, lockRevision: lock, catalogEpoch: 0, catalogGeneration: 0), writeGate: open
        )
        let loaded = GridLoadedSignature(epoch: 1, count: 1, absoluteOffsets: [0])
        return GridTitleFavoritesRun(
            basis: basis, extra: GridRunExtra(favorites: favorites, hiddenTick: 0, loaded: loaded, reload: 0), lockEpoch: epoch
        )
    }

    /// Gehaltene Werte unter dem Lauf: die Kennungen der Karten `a` und `b` (Titel `t:1`) und `c` (Titel `t:2`), die Titelmarken `lit`.
    private func state(
        _ run: GridTitleFavoritesRun, lit: [String], withIdentities: Bool = true, mark: Set<HiddenGroupKey> = []
    ) -> GridTitleFavoritesState {
        let cards = GridCardIdentities(
            byStream: withIdentities ? ["a": identity("t:1"), "b": identity("t:1"), "c": identity("t:2")] : [:],
            byDirectory: [:], generation: generation, mark: mark
        )
        return GridTitleFavoritesState(
            titles: TitleFavoriteHeld(key: run.titlesKey, builtFor: run.lockEpoch, value: Set(lit.map(form))),
            cards: TitleFavoriteHeld(key: run.cardsKey, builtFor: run.lockEpoch, value: cards)
        )
    }

    // MARK: - Entscheidung (RS5b, Stern und Menü aus einer Quelle)

    /// RS5b: Eine eigene Zeile, deren Kennung nicht unter den Titeln steht (über 500 Favoriten, fremde Kennung, unmittelbar nach dem eigenen
    /// Tipp): Anzeige **und** Menü sind der Basisweg. Rot: den Basis-Rückfall aus `resolve` entfernen (dann wäre das Menü titelweit).
    @Test func rs5bAnOwnRowOutsideTheTitlesIsTheBaseForDisplayAndMenu() {
        let run = makeRun()
        let decision = GridTitleFavorites.resolve(card: .stream("a"), ownRow: true, state: state(run, lit: []), now: run)
        #expect(decision == GridCardFavorite(star: true, menu: .base(removes: true)))
    }

    private struct Row: CustomTestStringConvertible {
        let own: Bool
        let lit: Bool
        let identities: Bool
        let operating: Bool
        let expectStar: Bool
        let expectTitle: Bool
        var testDescription: String { "own=\(own) lit=\(lit) identity=\(identities) operating=\(operating)" }
    }

    /// Die Wertetafel der Entscheidung: Der Stern ist „eigene Zeile oder Titel leuchtet“; das Menü ist nur titelweit, wenn es eine Betriebsart,
    /// eine Kennung und keine eigene Zeile außerhalb der Titel gibt; und wo es titelweit ist, zeigt es genau den Zustand des Sterns.
    @Test(arguments: [
        Row(own: false, lit: false, identities: true, operating: true, expectStar: false, expectTitle: true),
        Row(own: false, lit: true, identities: true, operating: true, expectStar: true, expectTitle: true),
        Row(own: true, lit: true, identities: true, operating: true, expectStar: true, expectTitle: true),
        Row(own: true, lit: false, identities: true, operating: true, expectStar: true, expectTitle: false),
        Row(own: false, lit: true, identities: false, operating: true, expectStar: false, expectTitle: false),
        Row(own: true, lit: true, identities: false, operating: true, expectStar: true, expectTitle: false),
        Row(own: false, lit: true, identities: true, operating: false, expectStar: false, expectTitle: false),
        Row(own: true, lit: false, identities: true, operating: false, expectStar: true, expectTitle: false)
    ])
    private func theStarAndTheMenuComeFromOneDecision(row: Row) {
        let run = makeRun()
        let held = state(run, lit: row.lit ? ["t:1"] : [], withIdentities: row.identities)
        let decision = GridTitleFavorites.resolve(card: .stream("a"), ownRow: row.own, state: held, now: row.operating ? run : nil)
        #expect(decision.star == row.expectStar)
        if case .title = decision.menu { #expect(row.expectTitle && decision.menu.removes == decision.star) } else {
            #expect(!row.expectTitle && decision.menu.removes == row.own, "der Basisweg zeigt die eigene Zeile")
        }
        #expect(GridTitleFavorites.badge(card: .stream("a"), ownRow: row.own, state: held, now: row.operating ? run : nil) == decision.star)
    }

    /// Ein gehaltener Wert eines anderen Schlüssels (Favoriten-Signatur) oder einer anderen Sperr-Epoche gilt nicht: Stern und Menü sind
    /// dann der Basisweg. Rot: `Held.value(under:lockEpoch:)` durch den bloßen Wert ersetzen.
    @Test func aHeldValueOfAnotherKeyOrEpochIsTheBase() {
        let run = makeRun(favorites: ["x"])
        let held = state(run, lit: ["t:1"])
        let otherKey = makeRun(favorites: ["x", "y"])
        #expect(GridTitleFavorites.resolve(card: .stream("b"), ownRow: false, state: held, now: otherKey).menu == .base(removes: false))
        let epoch = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0)
        let lockedRun = makeRun(favorites: ["x"], epoch: epoch)
        let locked = GridTitleFavorites.resolve(card: .stream("b"), ownRow: false, state: held, now: lockedRun)
        #expect(locked == GridCardFavorite(star: false, menu: .base(removes: false)))
    }

    // MARK: - Menü-Tipp mit festen Händen

    /// Eine Welt aus festen Größen: die Entscheidungen von jetzt (die letzte gilt weiter), die Marke, das Deck und die Aufrufzähler.
    @MainActor private final class World {
        var decisions: [GridMenu?]
        var mark: Set<HiddenGroupKey>? = []
        var deck: Result<TitleFavoriteDeck?, any Error>
        var onDeckRead: (() -> Void)?
        /// Ist es gesetzt, ist die Entscheidung von jetzt dieses Ziel **mit der Epoche von jetzt** (wie `resolve` es täte).
        var follows: GridMenuTarget?
        var writeResult: Result<TitleFavoriteOutcome, any Error> = .success(.applied)
        let rounds = TitleFavoriteRounds()
        let box: ContentLockSnapshotBox
        private(set) var decideCalls = 0
        private(set) var deckReads = 0
        private(set) var begun = 0
        private(set) var tickets: [TitleFavoriteTicket] = []

        init(decisions: [GridMenu?], deck: Result<TitleFavoriteDeck?, any Error>, box: ContentLockSnapshotBox) {
            self.decisions = decisions
            self.deck = deck
            self.box = box
        }

        func nextDecision() -> GridMenu? {
            decideCalls += 1
            if let follows {
                return .title(GridMenuTarget(
                    card: follows.card, identity: follows.identity, removes: follows.removes, titlesKey: follows.titlesKey,
                    cardsKey: follows.cardsKey, generation: follows.generation, mark: follows.mark, visit: follows.visit,
                    userGeneration: TitleGroupingUserSetting.generation
                ))
            }
            return decisions.count > 1 ? decisions.removeFirst() : decisions.first ?? nil
        }

        func hands() -> GridMenuHands {
            GridMenuHands(
                decide: { self.nextDecision() }, mark: { self.mark }, locks: { .off }, userEnabled: { true },
                stamp: {
                    self.begun += 1
                    return GridMenuStamp(rounds: self.rounds, round: self.rounds.begin(), lockBox: self.box, lockRevision: 0, gateGeneration: 0, resetEpoch: 0)
                },
                deck: { _, _, _, _ in
                    self.deckReads += 1
                    self.onDeckRead?()
                    return self.deck
                },
                ticket: { shown, deck, stamp in
                    let ticket = TitleFavoriteTicket(
                        origin: shown.origin, titleKey: shown.identity.titleKey, deckGeneration: deck.generation, intent: shown.intent,
                        lockBox: stamp.lockBox, lockRevision: stamp.lockRevision, gateGeneration: stamp.gateGeneration,
                        resetEpoch: stamp.resetEpoch, rounds: stamp.rounds, round: stamp.round,
                        userGeneration: shown.userGeneration
                    )
                    self.tickets.append(ticket)
                    return ticket
                },
                write: { _ in try self.writeResult.get() }
            )
        }
    }

    private func target(removes: Bool, card: GridCard = .stream("b"), key: String = "t:1") -> GridMenuTarget {
        let run = makeRun()
        return GridMenuTarget(
            card: card, identity: identity(key), removes: removes, titlesKey: run.titlesKey, cardsKey: run.cardsKey, generation: generation,
            mark: [], visit: 1
        )
    }

    private func streamDeck(_ ids: [String], key: String = "t:1", generation: UUID? = nil) -> TitleFavoriteDeck {
        .stream(TitleVersionDeck(
            entry: .film(sourceID: source, streamID: ids.first ?? "a"),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: key), generation: generation ?? self.generation,
            versions: ids.map { CachedChannelSnapshot(streamID: $0, name: "Film \($0)", groupTitle: "G", kind: .vod, sourceID: source) }
        ))
    }

    private func world(
        _ shown: GridMenuTarget, deck: Result<TitleFavoriteDeck?, any Error>? = nil, decisions: [GridMenu?]? = nil
    ) -> World {
        let parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
        return World(
            decisions: decisions ?? [.title(shown)], deck: deck ?? .success(streamDeck(["a", "b"])), box: parental.snapshotBox
        )
    }

    /// Der gezeigte Zustand ist die Absicht: „entfernen“ ist `.off`, „hinzufügen“ ist `.on`; Ursprung ist die Karte selbst, Kennung und
    /// Generation kommen aus dem Deck. Rot: die Absicht aus der eigenen Zeile statt aus dem gezeigten Zustand nehmen.
    @Test(arguments: [true, false])
    func theIntentIsTheShownStateAndTheOriginIsTheCard(removes: Bool) async throws {
        let shown = target(removes: removes)
        let world = world(shown)
        let outcome = await GridTitleFavorites.menuTap(shown, hands: world.hands())
        #expect(outcome == .written(.applied))
        let ticket = try #require(world.tickets.first)
        #expect(world.tickets.count == 1 && ticket.origin == .film(sourceID: source, streamID: "b"))
        #expect(ticket.intent == (removes ? .off : .on) && ticket.titleKey == "t:1" && ticket.deckGeneration == generation)
    }

    /// Eine gemerkte alte Menüaktion wirkt nie unter einem neuen Stand: Weicht die Entscheidung von jetzt ab (Favoriten, Erfassung, Tor,
    /// Karte nicht mehr im Raster oder nur noch der Basisweg), beginnt weder eine Runde noch eine Deck-Lesung, und nichts wird geschrieben.
    /// Rot: die Prüfung **vor** dem `await` entfernen (dann beginnt die Runde und die Deck-Lesung trotzdem).
    @Test(arguments: StaleCase.allCases)
    func aStaleMenuActionStartsNothing(which: StaleCase) async {
        let shown = target(removes: false)
        let now: GridMenu?
        switch which {
        case .cardGone: now = nil
        case .baseOnly: now = .base(removes: false)
        case .anotherOrder: now = .title(GridMenuTargetFixture.other)
        }
        let world = world(shown, decisions: [now])
        let outcome = await GridTitleFavorites.menuTap(shown, hands: world.hands())
        #expect(outcome == .rejected(.state))
        #expect(world.begun == 0 && world.deckReads == 0 && world.tickets.isEmpty)
    }

    /// RS11: Wechselt die Erfassung (oder irgendein Teil der Entscheidung) **während** der Deck-Lesung, wird nichts geschrieben. Rot: die
    /// Prüfung **nach** dem `await` entfernen (dann wird mit dem Ticket der alten Erfassung geschrieben).
    @Test func rs11AChangeDuringTheDeckReadWritesNothing() async {
        let shown = target(removes: true)
        let world = world(shown, decisions: [.title(shown), .base(removes: false)])
        let outcome = await GridTitleFavorites.menuTap(shown, hands: world.hands())
        #expect(outcome == .rejected(.state))
        #expect(world.deckReads == 1 && world.begun == 1 && world.tickets.isEmpty, "gelesen und eine Runde begonnen, aber nie ein Ticket")
    }

    /// RS11 (Marke): Eine andere oder unlesbare Ausblendungsmarke von jetzt schreibt nichts. Rot: den Markenvergleich entfernen.
    @Test(arguments: [Set<HiddenGroupKey>?.none, Set([HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "X")])])
    func rs11ADifferentOrUnreadableMarkWritesNothing(mark: Set<HiddenGroupKey>?) async {
        let shown = target(removes: true)
        let world = world(shown)
        world.mark = mark
        #expect(await GridTitleFavorites.menuTap(shown, hands: world.hands()) == .rejected(.mark))
        #expect(world.tickets.isEmpty)
    }

    /// RS11 (Abbruch): Wird der Tipp während der Deck-Lesung abgebrochen, wird nichts geschrieben, und der Abbruch ist kein Fehler des Decks.
    /// Rot: die Abbruchprüfung entfernen (dann endet der abgebrochene Tipp mit einem Ticket).
    @Test func rs11ACancelledTapWritesNothing() async {
        let shown = target(removes: true)
        let world = world(shown)
        let hands = world.hands()
        let task = Task { await GridTitleFavorites.menuTap(shown, hands: hands) }
        world.onDeckRead = { task.cancel() }
        #expect(await task.value == .rejected(.cancelled))
        #expect(world.tickets.isEmpty)
    }

    /// RS12: Ein Deck, das nicht zur Karte gehört, schreibt nichts: Lesefehler, kein Deck, andere Kennung, andere Generation, andere Form,
    /// die Karte nicht im Deck. Rot: je Fall der Vergleich der Prüfung (`matches`); jeder Fall prüft genau einen.
    @Test(arguments: DeckCase.allCases)
    func rs12ADeckThatDoesNotBelongToTheCardWritesNothing(which: DeckCase) async {
        let shown = target(removes: true)
        let deck: Result<TitleFavoriteDeck?, any Error>
        switch which {
        case .readFailure: deck = .failure(Failure())
        case .noDeck: deck = .success(nil)
        case .otherKey: deck = .success(streamDeck(["a", "b"], key: "t:other"))
        case .otherGeneration: deck = .success(streamDeck(["a", "b"], generation: UUID()))
        case .otherForm:
            let ref = SeriesDirectoryRef(sourceID: source, groupTitle: "G", seriesKey: "b")
            deck = .success(.directory(SeriesDirectoryDeck(entry: ref, titleKey: "t:1", generation: generation, versions: [])))
        case .cardNotInDeck: deck = .success(streamDeck(["a", "c"]))
        }
        let world = world(shown, deck: deck)
        #expect(await GridTitleFavorites.menuTap(shown, hands: world.hands()) == .rejected(.deck))
        #expect(world.tickets.isEmpty)
    }

    enum StaleCase: CaseIterable { case cardGone, baseOnly, anotherOrder }

    enum DeckCase: CaseIterable { case readFailure, noDeck, otherKey, otherGeneration, otherForm, cardNotInDeck }

    /// Ein Wurf des Schreibers ist eine Ablehnung (`writeFailed`), kein Zustand; die Ablehnung des Repositorys steht als Ergebnis des
    /// Repositorys. Rot: den Wurf durchreichen (der Test würde abbrechen).
    @Test func aThrowingWriterIsARejectionAndTheRepositoryRejectionIsReported() async {
        let shown = target(removes: true)
        let thrower = world(shown)
        thrower.writeResult = .failure(Failure())
        #expect(await GridTitleFavorites.menuTap(shown, hands: thrower.hands()) == .rejected(.writeFailed))
        let refused = world(shown)
        refused.writeResult = .success(.rejected(.gate))
        #expect(await GridTitleFavorites.menuTap(shown, hands: refused.hands()) == .written(.rejected(.gate)))
    }

    // MARK: - Nutzerschalter (B-908 P7-4)

    private func withSwitch(_ body: () async -> Void) async {
        let previous = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        defer { if let previous { TitleGroupingUserSetting.setEnabled(previous) } else { TitleGroupingUserSetting.reset() } }
        TitleGroupingUserSetting.setEnabled(true)
        await body()
    }

    /// Ein gebautes Menü, Aus und An vor dem Tipp: Die Entscheidung von jetzt trägt eine andere Epoche. Es beginnt keine Runde, keine
    /// Deck-Lesung, nichts wird geschrieben. Rot: die Epoche aus dem Vergleich der Ziele nehmen.
    @Test func aMenuHeldAcrossOffAndOnBeginsNoRound() async {
        await withSwitch {
            let shown = target(removes: true)
            let world = world(shown)
            world.follows = shown
            TitleGroupingUserSetting.setEnabled(false)
            TitleGroupingUserSetting.setEnabled(true)
            #expect(await GridTitleFavorites.menuTap(shown, hands: world.hands()) == .rejected(.state))
            #expect(world.begun == 0 && world.deckReads == 0 && world.tickets.isEmpty)
        }
    }

    /// Aus und An **während** der Deck-Lesung, ohne Renderdurchlauf dazwischen: Nach dem Abruf ist die Entscheidung von jetzt eine
    /// andere, kein Ticket entsteht. Rot: wie oben.
    @Test func offAndOnDuringTheDeckReadWritesNothing() async {
        await withSwitch {
            let shown = target(removes: true)
            let world = world(shown)
            world.follows = shown
            world.onDeckRead = {
                TitleGroupingUserSetting.setEnabled(false)
                TitleGroupingUserSetting.setEnabled(true)
            }
            #expect(await GridTitleFavorites.menuTap(shown, hands: world.hands()) == .rejected(.state))
            #expect(world.deckReads == 1 && world.tickets.isEmpty)
        }
    }

    /// Das Ticket trägt genau die gezeigte Epoche (nicht die von später).
    @Test func theTicketCarriesTheShownEpoch() async throws {
        await withSwitch {
            let shown = target(removes: true)
            let world = world(shown)
            #expect(await GridTitleFavorites.menuTap(shown, hands: world.hands()) == .written(.applied))
            #expect(world.tickets.first?.userGeneration == shown.userGeneration)
        }
    }

    // MARK: - Besuch und Basisweg

    /// Ein Menü, das ohne Besuch gebaut wurde (Raster nicht sichtbar), oder ein Besuch, der während der Deck-Lesung wechselt (Verlassen,
    /// Rückkehr), schreibt nichts. Rot: `visit` aus der Entscheidung nehmen (dann wirkt die Aktion des früheren Besuchs).
    @Test func aMenuWithoutOrWithAnotherVisitWritesNothing() async {
        let noVisit = GridMenuTarget(
            card: .stream("b"), identity: identity("t:1"), removes: true, titlesKey: makeRun().titlesKey, cardsKey: makeRun().cardsKey,
            generation: generation, mark: [], visit: nil
        )
        let first = world(noVisit)
        var reports: [(GridTitleFavorites.MenuStateStage, [String])] = []
        var hooks = GridTitleFavoritesProbe.Hooks()
        hooks.menuStateRejected = { reports.append(($0, $1)) }
        GridTitleFavoritesProbe.hooks[source] = hooks
        #expect(await GridTitleFavorites.menuTap(noVisit, hands: first.hands()) == .rejected(.state))
        GridTitleFavoritesProbe.hooks[source] = nil
        #expect(first.begun == 0 && first.deckReads == 0)
        // B-986: Ohne Besuch entfällt die frische Entscheidung ganz (keine Favoriten-Lesung); die Diagnose nennt den Grund.
        #expect(first.decideCalls == 0)
        #expect(reports.map(\.0) == [.beforeDeck] && reports.map(\.1) == [["visit=nil"]])
        let shown = target(removes: true)
        let left = GridMenuTarget(
            card: shown.card, identity: shown.identity, removes: true, titlesKey: shown.titlesKey, cardsKey: shown.cardsKey,
            generation: generation, mark: [], visit: 2
        )
        let second = world(shown, decisions: [.title(shown), .title(left)])
        #expect(await GridTitleFavorites.menuTap(shown, hands: second.hands()) == .rejected(.state))
        #expect(second.tickets.isEmpty)
    }

    /// B-986: Eine Ablehnung `.state` nennt der Prüfnaht die Prüfung (vor oder nach dem Deck-Abruf) und genau die abweichenden Felder.
    /// Rot: die Stufe vertauschen oder ein Feld im Vergleich auslassen (dann fehlt es in der Meldung).
    @Test func aStateRejectionNamesItsStageAndFields() async {
        let shown = target(removes: true)
        #expect(GridTitleFavorites.stateDifference(shown, now: nil) == ["keine Entscheidung"])
        #expect(GridTitleFavorites.stateDifference(shown, now: .base(removes: true, visit: 1)) == ["Basisweg"])
        #expect(GridTitleFavorites.stateDifference(shown, now: .title(shown)).isEmpty)
        let changed = makeRun(favorites: ["x"])
        let later = GridMenuTarget(
            card: shown.card, identity: shown.identity, removes: true, titlesKey: changed.titlesKey, cardsKey: shown.cardsKey,
            generation: generation, mark: [], visit: 2
        )
        #expect(GridTitleFavorites.stateDifference(shown, now: .title(later)) == ["titlesKey.favorites", "visit"])

        var reports: [(GridTitleFavorites.MenuStateStage, [String])] = []
        var hooks = GridTitleFavoritesProbe.Hooks()
        hooks.menuStateRejected = { reports.append(($0, $1)) }
        GridTitleFavoritesProbe.hooks[source] = hooks
        defer { GridTitleFavoritesProbe.hooks[source] = nil }
        let stale = world(shown, decisions: [.title(later)])
        #expect(await GridTitleFavorites.menuTap(shown, hands: stale.hands()) == .rejected(.state))
        let during = world(shown, decisions: [.title(shown), .title(later)])
        #expect(await GridTitleFavorites.menuTap(shown, hands: during.hands()) == .rejected(.state))
        #expect(reports.map(\.0) == [.beforeDeck, .afterDeck])
        #expect(reports.map(\.1) == [["titlesKey.favorites", "visit"], ["titlesKey.favorites", "visit"]])
    }

    /// Der Basisweg **setzt** genau das Beschriftete („entfernen“ setzt `favorite: false`, „hinzufügen“ `true`); ob dabei etwas geschrieben wird,
    /// entscheidet der Zustand unter dem Tor. Rot: statt `!removes` die Absicht umkehren (dann setzt die Aktion das Gegenteil).
    @Test(arguments: [(true, true, true), (true, false, false), (false, false, true), (false, true, false)])
    func aBaseTapSetsExactlyWhatItLabelled(removes: Bool, stored: Bool, writes: Bool) async {
        let probe = BaseProbe(stored: stored)
        let outcome = await GridTitleFavorites.baseTap(removes: removes, visit: 1, hands: probe.hands())
        #expect(probe.requested == [!removes])
        #expect(probe.stored == !removes)
        #expect(outcome == .written(writes ? .applied : .unchanged))
    }

    /// Basisweg: ohne Besuch, nach einem Besuchswechsel **vor** dem Setzen (Annahmepunkt unter dem Tor), bei Abbruch und bei Fehler wird nichts
    /// gesetzt. Rot: je die Besuchsprüfung vor dem Setzen, der Annahmepunkt (Besuch, Abbruch).
    @Test(arguments: BaseCase.allCases)
    func aBaseTapNeverSetsOutsideItsVisit(which: BaseCase) async {
        let probe = BaseProbe(stored: true)
        var visit: Int? = 1
        switch which {
        case .noVisit: visit = nil
        case .leftBeforeSet: probe.token.set(nil)
        case .leftBeforeAcceptancePoint: probe.beforeAccept = { probe.token.set(nil) }
        case .failure: probe.fails = true
        case .cancelled: break
        }
        let hands = probe.hands()
        let chosen = visit
        let task = Task { await GridTitleFavorites.baseTap(removes: true, visit: chosen, hands: hands) }
        if which == .cancelled { probe.beforeAccept = { task.cancel() } }
        let outcome = await task.value
        #expect(probe.stored, "der Zustand ist unverändert")
        if which == .noVisit || which == .leftBeforeSet { #expect(probe.setCalls == 0, "ohne Besuch wird nicht einmal gesetzt") }
        let expected: GridTitleFavorites.MenuOutcome = switch which {
        case .failure: .rejected(.writeFailed)
        case .cancelled: .rejected(.cancelled)
        default: .rejected(.state)
        }
        #expect(outcome == expected)
    }

    enum BaseCase: CaseIterable { case noVisit, leftBeforeSet, leftBeforeAcceptancePoint, failure, cancelled }

    /// Zwei überlappende Aufträge derselben Absicht (Doppel-Entfernen, Doppel-Hinzufügen) setzen denselben Zustand und kehren sich nie um: Der
    /// zweite meldet „unverändert“. (Der Nachweis gegen den echten Umschalter liegt im Paket: `FavoriteSetStateTests`.)
    @Test(arguments: [true, false])
    func overlappingBaseTapsOfTheSameIntentNeverUndoEachOther(removes: Bool) async {
        let probe = BaseProbe(stored: removes)
        let (firstHands, secondHands) = (probe.hands(), probe.hands())
        let first = Task { await GridTitleFavorites.baseTap(removes: removes, visit: 1, hands: firstHands) }
        let second = Task { await GridTitleFavorites.baseTap(removes: removes, visit: 1, hands: secondHands) }
        let outcomes = [await first.value, await second.value]
        #expect(probe.stored == !removes)
        #expect(outcomes.contains(.written(.applied)) && outcomes.contains(.written(.unchanged)))
    }

    /// Ein Neulesen löst ein Menü-Tipp nur für den Besuch aus, dem er gehörte: Gehört er einem früheren Besuch (Verlassen und Rückkehr), bleibt der
    /// Ladezähler stehen; im eigenen Besuch steigt er bei „unverändert“. Rot: die Besuchsbedingung vor `noteMenuNotApplied` entfernen.
    @Test func aRejectionOfAnOldVisitRaisesNoReloadCounter() async {
        let model = GridTitleFavoritesModel()
        model.beginVisit()
        model.endVisit()
        model.beginVisit()
        let current = model.visit
        let probe = BaseProbe(stored: true)
        probe.token.set(current)
        await model.baseTap(sourceID: UUID(), removes: true, visit: 1, hands: probe.hands())
        #expect(model.reload == 0, "Basisweg: Tipp aus dem früheren Besuch")
        let shown = target(removes: true)
        let stale = world(shown, decisions: [.base(removes: false)])
        await model.menuTap(shown, hands: stale.hands())
        #expect(model.reload == 0, "Titelweg: Tipp aus dem früheren Besuch")
        let own = BaseProbe(stored: false)
        own.token.set(current)
        await model.baseTap(sourceID: UUID(), removes: true, visit: current, hands: own.hands())
        #expect(model.reload == 1, "eigener Besuch, Zustand schon erreicht: Neulesen")
    }

    /// Eine feste Welt für den Basisweg: ein Speicher mit einer Zeile (`stored`), der idempotente Setzer und der Annahmepunkt.
    @MainActor private final class BaseProbe {
        var stored: Bool
        let token = GridVisitToken()
        var beforeAccept: (() -> Void)?
        var fails = false
        private(set) var requested: [Bool] = []
        private(set) var setCalls = 0
        init(stored: Bool) {
            self.stored = stored
            token.set(1)
        }

        func hands() -> GridBaseHands {
            GridBaseHands(
                visit: { self.token.current },
                token: token,
                set: { favorite, accept in
                    self.setCalls += 1
                    self.beforeAccept?()
                    guard accept() else { return .declined }
                    if self.fails { throw Failure() }
                    self.requested.append(favorite)
                    if self.stored == favorite { return .unchanged }
                    self.stored = favorite
                    return .applied
                }
            )
        }
    }

    /// Der Ladezähler: Alles außer einem Schreibergebnis „angewendet“ und außer einem Abbruch erhöht ihn (die Seite liest ausdrücklich neu);
    /// ein Erfolg erhöht ihn nicht (die Favoriten-Signatur startet den Folgelauf). Rot: den Zähler bei jeder Ablehnung auslassen.
    @Test func everyRejectionExceptACancelRaisesTheReloadCounter() async {
        let model = GridTitleFavoritesModel()
        model.beginVisit()
        let shown = target(removes: true)
        let ok = world(shown)
        await model.menuTap(shown, hands: ok.hands())
        #expect(model.reload == 0, "angewendet: kein Zähler")
        let stale = world(shown, decisions: [.base(removes: true)])
        await model.menuTap(shown, hands: stale.hands())
        #expect(model.reload == 1)
        let refused = world(shown)
        refused.writeResult = .success(.rejected(.round))
        await model.menuTap(shown, hands: refused.hands())
        #expect(model.reload == 2)
        let unchanged = world(shown)
        unchanged.writeResult = .success(.unchanged)
        await model.menuTap(shown, hands: unchanged.hands())
        #expect(model.reload == 3)
        let cancelled = world(shown)
        let hands = cancelled.hands()
        let task = Task { await model.menuTap(shown, hands: hands) }
        cancelled.onDeckRead = { task.cancel() }
        _ = await task.value
        #expect(model.reload == 3, "ein Abbruch setzt nichts")
    }
}

/// Eine zweite Entscheidung für die Wertetafel „gemerkte alte Aktion“.
@MainActor
enum GridMenuTargetFixture {
    static var other: GridMenuTarget {
        let id = UUID()
        let basis = TitleFavoriteBasis(
            sourceID: id, kind: .vod, trigger: nil, writeGate: .init(isOpen: true, generation: 9)
        )
        let run = GridTitleFavoritesRun(
            basis: basis,
            extra: GridRunExtra(
                favorites: ["z"], hiddenTick: 0, loaded: GridLoadedSignature(epoch: 2, count: 0, absoluteOffsets: []), reload: 0
            ),
            lockEpoch: .off
        )
        return GridMenuTarget(
            card: .stream("b"), identity: TitleListIdentity(sourceID: id, kind: .vod, titleKey: "t:1")!, removes: false,
            titlesKey: run.titlesKey, cardsKey: run.cardsKey, generation: nil, mark: [], visit: 1
        )
    }
}
#endif
