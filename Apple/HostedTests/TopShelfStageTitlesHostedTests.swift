import Foundation
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-908 P6-5-2a (Plan §30.d TS1 bis TS3, TS8, TS9 und die Regeln `mayWrite`/`effective`): Die Titel-Regeln der Top-Shelf-
/// Bühne, rein und ohne Seite. Alle Fixtures sind erfunden; jede Aussage hängt an Werten und Zählern, nie an Wartezeiten.
@MainActor
@Suite struct TopShelfStageTitlesHostedTests {
    private let source = UUID()
    private let policy = EnrichmentPolicy.standard

    private func card(_ streamID: String, poster: String? = "https://anbieter.example/cover.jpg") -> HomeCard {
        HomeCard(
            id: streamID,
            target: .channel(CachedChannel(streamID: streamID, name: "Film \(streamID)", logoURL: poster, kind: .vod, sourceID: source)),
            item: CatalogItem(
                title: "Film \(streamID)", year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
                watchProgress: nil, posterURLString: poster
            )
        )
    }

    private func link(_ streamID: String) -> TopShelfDeepLink {
        TopShelfDeepLink(kind: .vod, sourceID: source, streamID: streamID)!
    }

    private func title(_ key: String) -> TitleListIdentity { TitleListIdentity(sourceID: source, kind: .vod, titleKey: key)! }

    private func ids(_ cards: [HomeCard]) -> [String] { cards.map(\.id) }

    // MARK: - TS1 bis TS3

    /// TS1: Ohne Titel-Identität (Vorgabe und ausdrücklich leer) ist die Auswahl bitgleich; nur das Sprungziel entdoppelt.
    @Test func ts1WithoutIdentitiesTheSelectionIsUnchanged() {
        let continueCards = [card("a"), card("b")]
        let discover = [card("b"), card("c")]
        let base = TopShelfStageMapping.imageRequests(continueCards: continueCards, discoverCards: discover)
        #expect(base.map(\.link) == [link("a"), link("b"), link("c")])
        #expect(TopShelfStageMapping.imageRequests(continueCards: continueCards, discoverCards: discover, titleIdentity: [:]) == base)
    }

    /// TS2: Weiterschauen und Entdecken tragen denselben Titel (verschiedene Sprungziele): eine Kachel, die von Weiterschauen.
    /// Rot, wenn nur über das Sprungziel entdoppelt wird.
    @Test func ts2ContinueAndDiscoverWithTheSameTitleGiveOneTile() {
        let identities = [link("a"): title("t:1"), link("x"): title("t:1"), link("y"): title("t:2")]
        let requests = TopShelfStageMapping.imageRequests(
            continueCards: [card("a")], discoverCards: [card("x"), card("y")], titleIdentity: identities
        )
        #expect(requests.map(\.link) == [link("a"), link("y")])
    }

    /// TS3: Zwei Entdecken-Karten desselben Titels: eine Kachel (`selectDiscover`). Rot, wenn die Identität nicht gezählt wird.
    @Test func ts3TwoDiscoverCardsOfOneTitleGiveOneTile() {
        let cards = [card("x"), card("y"), card("z")]
        let identities = [link("x"): title("t:1"), link("y"): title("t:1"), link("z"): title("t:2")]
        let chosen = TopShelfStageMapping.selectDiscover(cards, taken: [], limit: 8, policy: policy) { _ in identities }
        #expect(ids(chosen.cards) == ["x", "z"])
        #expect(chosen.identities == [link("x"): title("t:1"), link("z"): title("t:2")], "die Identitäten der gewählten Karten kommen mit zurück")
    }

    /// Weiterschauen hat Vorrang: Ein Titel, den es schon trägt (`taken`), steht nicht noch einmal in Entdecken. Rot, wenn
    /// `taken` nicht in die Menge der gesehenen Titel geht.
    @Test func ts2TakenTitlesAreNotSelectedAgain() {
        let identities = [link("x"): title("t:1"), link("y"): title("t:2")]
        let chosen = TopShelfStageMapping.selectDiscover(
            [card("x"), card("y")], taken: [title("t:1")], limit: 8, policy: policy
        ) { _ in identities }
        #expect(ids(chosen.cards) == ["y"])
    }

    /// Ohne Identität ist jede Karte ein eigener Titel; nicht bühnentaugliche (ohne Bild) fallen weg und zählen nicht.
    @Test func cardsWithoutAnIdentityAreOwnTitlesAndImagelessOnesDrop() {
        let cards = [card("x"), card("kahl", poster: nil), card("y")]
        let chosen = TopShelfStageMapping.selectDiscover(cards, taken: [], limit: 8, policy: policy) { _ in [:] }
        #expect(ids(chosen.cards) == ["x", "y"])
    }

    /// Das Kontingent deckelt die Zahl der Titel. Rot, wenn `limit` nicht greift.
    @Test func theQuotaCapsTheTitles() {
        let cards = (0..<20).map { card("s\($0)") }
        let chosen = TopShelfStageMapping.selectDiscover(cards, taken: [], limit: 8, policy: policy) { _ in [:] }
        #expect(chosen.cards.count == 8)
    }

    // MARK: - TS9

    /// TS9: 130 Karten, die ersten 50 sind Dubletten von drei Titeln: Der Rückruf läuft in Blöcken zu 50, der zweite Block
    /// füllt das Kontingent, ein dritter Block wird nicht mehr gelesen (zwei Aufrufe, je höchstens 50 Karten). Rot, wenn alle
    /// Karten in einem Aufruf aufgelöst werden.
    @Test func ts9CandidatesAreResolvedInBlocksOfFiftyUntilTheQuotaIsFull() {
        let cards = (0..<130).map { card("s\($0)") }
        var identities: [TopShelfDeepLink: TitleListIdentity] = [:]
        for (index, card) in cards.enumerated() {
            guard let target = TopShelfStageMapping.deepLink(for: card.target) else { continue }
            identities[target] = index < 50 ? title("t:\(index % 3)") : title("u:\(index)")
        }
        var sizes: [Int] = []
        let chosen = TopShelfStageMapping.selectDiscover(cards, taken: [], limit: 8, policy: policy) { block in
            sizes.append(block.count)
            return identities
        }
        #expect(sizes == [50, 50], "zwei Blöcke zu 50, der dritte wird nicht gelesen")
        #expect(chosen.cards.count == 8, "drei Titel aus Block 1 plus fünf aus Block 2")
        #expect(Set(chosen.identities.values).count == 8)
    }

    /// Der eigene Durchlauf der Bühne liest nur Filme (Folgen und Serien haben dort kein Sprungziel). Die Wirkung ist am
    /// Ergebnis nicht zu sehen (eine Folgenkarte besteht die Bildprüfung nie), sie spart nur Join und Anker; deshalb wird die
    /// Beschränkung als Regel geprüft. Rot, wenn sie fehlt.
    @Test func theStagePassReadsOnlyFilms() {
        let bound = ContinueStageBound(limit: 10) { _ in true }
        #expect(bound.allowedKinds([.vod, .series, .live]) == [.vod])
        #expect(bound.allowedKinds([.series, .live]).isEmpty, "ist die Art ausgeblendet, bleibt nichts")
    }

    // MARK: - TS8

    private func mode(_ on: Bool) -> TitleListMode { TitleListMode(isGrouping: on, gate: .init(isOpen: on, generation: 0)) }

    /// TS8: Gleiche Sperrstände: kein eigener Durchlauf. Rot, wenn der Vergleich fehlt.
    @Test func ts8EqualLockStatesNeedNoOwnPass() {
        #expect(!TopShelfStageMapping.needsOwnPass(mode: mode(true), shown: .off, stage: .off))
        #expect(TopShelfStageMapping.needsOwnPass(mode: mode(true), shown: .off, stage: .lockEverything))
        #expect(TopShelfStageMapping.needsOwnPass(mode: mode(true), shown: nil, stage: .off), "keine gezeigten Reihen: eigener Durchlauf")
    }

    /// TS7 (Regel): Tor zu oder Schalter aus: nie ein eigener Durchlauf, auch bei abweichenden Ständen. Rot, wenn die
    /// Betriebsart nicht vor dem Vergleich geprüft wird.
    @Test func ts7WithoutAModeThereIsNeverAnOwnPass() {
        #expect(!TopShelfStageMapping.needsOwnPass(mode: mode(false), shown: .off, stage: .lockEverything))
    }

    // MARK: - Erfassung

    private func capture(gate: Int = 0, lock: Int = 0, epoch: Int = 0, generation: Int = 0) -> TitleListCapture {
        TitleListCapture(
            mode: TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: gate)),
            lockRevision: lock, catalogEpoch: epoch, catalogGeneration: generation
        )
    }

    private func order(capture: TitleListCapture?, mark: Set<HiddenGroupKey>?) -> TopShelfStageMapping.Order {
        TopShelfStageMapping.Order(
            continueCards: [card("c")], discoverCards: [card("d")], identities: [link("c"): title("t:1")], capture: capture,
            hiddenMark: mark, basis: TopShelfStageBasis(continueCards: [card("b1")], discoverCards: [card("b2")])
        )
    }

    private func key(_ group: String) -> HiddenGroupKey { HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: group) }

    @Test func aPlainOrderMayAlwaysWrite() {
        let plain = TopShelfStageMapping.Order.plain(continueCards: [card("a")], discoverCards: [])
        #expect(TopShelfStageMapping.mayWrite(order: plain, captureNow: capture(lock: 9), markNow: nil))
    }

    @Test func theSameStateMayWrite() {
        let order = order(capture: capture(), mark: [key("A")])
        #expect(TopShelfStageMapping.mayWrite(order: order, captureNow: capture(), markNow: [key("A")]))
    }

    /// Jeder Bestandteil der Erfassung verwirft einzeln. Rot, wenn der Bestandteil nicht verglichen wird.
    @Test(arguments: ["gate", "lock", "epoch", "generation", "mode"])
    func eachComponentOfTheCaptureDiscards(component: String) {
        let now: TitleListCapture? = switch component {
        case "gate": capture(gate: 1)
        case "lock": capture(lock: 1)
        case "epoch": capture(epoch: 1)
        case "generation": capture(generation: 1)
        default: nil
        }
        let order = order(capture: capture(), mark: [key("A")])
        #expect(!TopShelfStageMapping.mayWrite(order: order, captureNow: now, markNow: [key("A")]))
    }

    /// Eine andere frische Marke verwirft; Hin-und-zurück (gleiche Menge) gilt als gültig. Rot, wenn die Marke fehlt.
    @Test func anotherMarkDiscards() {
        let order = order(capture: capture(), mark: [key("A")])
        #expect(!TopShelfStageMapping.mayWrite(order: order, captureNow: capture(), markNow: [key("A"), key("B")]))
        #expect(!TopShelfStageMapping.mayWrite(order: order, captureNow: capture(), markNow: nil), "nicht lesbar ist nie gleich")
    }

    /// Nutzerentscheid: Ist die frische Marke nicht lesbar, gilt der Rückfall ohne Bündelung (Basis-Karten, keine
    /// Identitäten, keine Marke, Erfassung bleibt) und darf bei gleicher Erfassung geschrieben werden. Rot, wenn der
    /// Auftrag selbst bleibt.
    @Test func anUnreadableMarkFallsBackToTheUnbundledBasis() {
        let order = order(capture: capture(), mark: [key("A")])
        let effective = TopShelfStageMapping.effective(order: order, markNow: nil)
        #expect(ids(effective.continueCards) == ["b1"])
        #expect(ids(effective.discoverCards) == ["b2"])
        #expect(effective.identities.isEmpty)
        #expect(effective.hiddenMark == nil)
        #expect(effective.capture == capture())
        #expect(TopShelfStageMapping.mayWrite(order: effective, captureNow: capture(), markNow: nil))
        #expect(!TopShelfStageMapping.mayWrite(order: effective, captureNow: capture(lock: 1), markNow: nil), "Sperre wird weiter geprüft")
        // Lesbare Marke: der Auftrag bleibt wie er ist.
        #expect(ids(TopShelfStageMapping.effective(order: order, markNow: [key("A")]).continueCards) == ["c"])
    }
}
