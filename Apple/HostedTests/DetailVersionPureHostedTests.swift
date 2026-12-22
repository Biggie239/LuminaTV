import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4a-2 (Plan §24.5), die reinen App-Typen: V1 bis V4 (`DetailVersionVisit`, `DetailVersionChoice`) und
/// D1 bis D3 (`DetailVersionPresentation`).
@Suite struct DetailVersionPureHostedTests {
    private let source = UUID()

    private func row(_ id: String, group: String? = nil) -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: id, name: "Film \(id)", groupTitle: group, kind: .vod, sourceID: source)
    }

    private func entryRef(_ id: String) -> TitleEntryRef { .film(sourceID: source, streamID: id) }

    private func stamp(_ id: String = "a", revision: Int = 0, epoch: Int = 0) -> TitleDeckStamp {
        TitleDeckStamp(entry: entryRef(id), revision: revision, catalogEpoch: epoch)
    }

    private func deck(_ ids: [String], entry: String? = nil) -> TitleVersionDeck {
        let rows = ids.enumerated().map { row($0.element, group: $0.offset == 0 ? "DE | Filme" : "EN | Movies") }
        return TitleVersionDeck(
            entry: entryRef(entry ?? ids[0]),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:1"), generation: nil, versions: rows
        )
    }

    private func visit(gate: Bool = true, user: Bool = true, kind: ChannelKind = .vod, platform: Bool = true) -> DetailVersionVisit {
        DetailVersionVisit(kind: kind, gateOpen: gate, userEnabled: user, platformAllows: platform).bound(to: row("a"))
    }

    /// `switchTo` verändert den Wert; im `#expect` darf nichts mutiert werden, daher dieser Umweg.
    private func change(_ visit: inout DetailVersionVisit, _ row: CachedChannelSnapshot, entry: CachedChannelSnapshot, visit number: Int) -> Bool {
        visit.switchTo(row, entry: entry, visit: number)
    }

    // MARK: - V1: die Betriebsart ist eingefroren

    @Test func v1BetriebsartBleibtNachSchalterwechselUnveraendert() {
        // Aktiv → inaktiv → aktiv. Der Besuch wurde einmal erzeugt; spätere Schalter ändern ihn nicht,
        // weil er sie nie wieder liest. Ein neuer Besuch liest den Stand neu.
        var open = visit(gate: true, user: true)
        #expect(open.isOperating)
        _ = visit(gate: false, user: false)   // der Schalter fällt: ein anderer Besuch, nicht dieser
        #expect(open.isOperating)
        let closed = visit(gate: true, user: false)
        #expect(!closed.isOperating)
        let again = visit(gate: true, user: true)
        #expect(again.isOperating)
        #expect(change(&open, row("b"), entry: row("a"), visit: 0))
        #expect(open.isOperating, "ein Wechsel ändert die Betriebsart nicht")
    }

    @Test func v1AusgeschalteterBesuchZeigtImmerDenEinstiegUndWechseltNie() {
        var off = visit(user: false)
        #expect(off.shown(for: row("a")).streamID == "a")
        #expect(!change(&off, row("b"), entry: row("a"), visit: 0))
        #expect(off.shown(for: row("a")).streamID == "a")
        #expect(off.number == 0)
    }

    // MARK: - V2: die gewechselte Fassung gilt nicht für einen anderen Einstieg

    @Test func v2GewechselteFassungGiltNichtFuerAnderenEinstieg() {
        var current = visit()
        #expect(change(&current, row("b"), entry: row("a"), visit: 0))
        #expect(current.shown(for: row("a")).streamID == "b")
        #expect(current.shown(for: row("c")).streamID == "c", "Hülle für anderen Einstieg wiederverwendet: der Einstieg selbst")
    }

    @Test func v2NachWechselZaehltDieBesuchsnummerAuchBeiAZuBZuA() {
        var current = visit()
        #expect(change(&current, row("b"), entry: row("a"), visit: 0))
        #expect(current.number == 1)
        #expect(change(&current, row("a"), entry: row("a"), visit: 1))
        #expect(current.number == 2)
        #expect(current.shown(for: row("a")).streamID == "a")
        #expect(!change(&current, row("b"), entry: row("a"), visit: 0), "ein Tipp aus dem ersten Menü ist nie mehr gültig")
    }

    @Test func v2EinBesuchWechseltNurUnterDerIdentitaetSeinesEinstiegs() {
        var current = visit()
        // Ein Rückruf eines anderen Einstiegs (die Hülle wurde für X wiederverwendet) schreibt nichts.
        #expect(!change(&current, row("b"), entry: row("x"), visit: 0))
        #expect(current.number == 0 && current.switched == nil)
        // Ohne Bindung (nur die Vorlage der Hülle) wechselt nie.
        var template = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true)
        #expect(!change(&template, row("b"), entry: row("a"), visit: 0))
        // Ein Besuch, der an X gebunden ist, ignoriert die Wahl, die für A gespeichert war.
        var forX = visit().bound(to: row("x"))
        #expect(forX.shown(for: row("a")).streamID == "a", "keine Wahl vor dem ersten Wechsel")
        #expect(change(&forX, row("y"), entry: row("x"), visit: 0))
        #expect(forX.shown(for: row("x")).streamID == "y")
        #expect(forX.shown(for: row("a")).streamID == "a", "gebunden an X: A bleibt A")
        #expect(!change(&forX, row("b"), entry: row("a"), visit: 1), "ein Rückruf von A")
    }

    // MARK: - V3: fremde Quelle, fremde Art, die eigene Fassung

    @Test func v3SwitchToLehntFremdeQuelleArtUndEigeneFassungAb() {
        var current = visit()
        let foreignSource = CachedChannelSnapshot(streamID: "b", name: "Film b", kind: .vod, sourceID: UUID())
        let series = CachedChannelSnapshot(streamID: "b", name: "Serie b", kind: .series, sourceID: source)
        #expect(!change(&current, foreignSource, entry: row("a"), visit: 0))
        #expect(!change(&current, series, entry: row("a"), visit: 0))
        #expect(!change(&current, row("a"), entry: row("a"), visit: 0), "nicht die eigene")
        #expect(current.number == 0)
        #expect(current.switched == nil)
    }

    @Test func v3ChoiceGiltNurMitBesuchLaufStempelMitgliedschaftUndOffenemTor() {
        let current = deck(["a", "b", "c"])
        let token = DetailVersionToken(visit: 0, run: 1, stamp: stamp())
        let choice = DetailVersionChoice(streamID: "b", token: token)
        func resolve(
            _ choice: DetailVersionChoice, deck: TitleVersionDeck? = current, run: Int = 1, stamp: TitleDeckStamp? = nil,
            visit: Int = 0, shown: String = "a", gate: Bool = true
        ) -> CachedChannelSnapshot? {
            choice.resolve(
                deck: deck, current: DetailVersionToken(visit: visit, run: run, stamp: stamp ?? self.stamp()),
                shownStreamID: shown, gateOpen: gate
            )
        }
        #expect(resolve(choice)?.streamID == "b")
        #expect(resolve(choice, run: 2) == nil, "neuer Deck-Lauf (gleicher Kandidat im Ersatzdeck)")
        #expect(resolve(choice, stamp: stamp(revision: 1)) == nil, "Stempel geändert")
        #expect(resolve(choice, visit: 1) == nil, "A→B→A: Besuch ist weitergezählt")
        #expect(resolve(choice, gate: false) == nil, "Lese-Tor zu")
        #expect(resolve(choice, deck: nil) == nil, "kein Deck")
        #expect(resolve(choice, shown: "b") == nil, "die eigene Fassung")
        #expect(resolve(DetailVersionChoice(streamID: "z", token: token)) == nil, "nicht im Deck")
        #expect(resolve(choice, deck: deck(["a", "b"], entry: "x")) == nil, "Deck eines anderen Einstiegs")
    }

    // MARK: - V4, VT1: Plattform-Naht (seit B-908 P4d-2 ist die Fassungswahl auch auf dem Apple TV an)

    /// Früher `v4AppleTvIstNieAn`: Die Konstante `platformOffersSwitch` gibt es nicht mehr; geblieben ist die Naht `platformAllows`.
    /// Ist sie aus, arbeitet nichts; die Vorgabe ist auf jeder Plattform an.
    @Test func v4PlatformNahtAusSchaltetAusUndDieVorgabeIstAufJederPlattformAn() {
        #expect(!visit(platform: false).isOperating, "Naht aus: nichts arbeitet")
        #expect(DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true).isOperating, "Vorgabe: an (iOS und Apple TV gleich)")
    }

    /// VT1: Alle drei Fabriken (Film, Xtream-Serie, M3U-Verzeichnis) folgen derselben Naht: ohne `platformAllows` arbeitet nichts,
    /// mit der Vorgabe wie auf iOS; Tor, Schalter und Art entscheiden unverändert.
    @Test func vt1AlleDreiFabrikenFolgenDerPlattformNahtUndDerVorgabeAn() {
        #expect(!DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true, platformAllows: false).isOperating)
        #expect(!DetailVersionVisit.series(gateOpen: true, userEnabled: true, isXtream: true, platformAllows: false).isOperating)
        #expect(!DetailDirectoryVisit(gateOpen: true, userEnabled: true, isM3U: true, platformAllows: false).isOperating)
        #expect(DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true).isOperating)
        #expect(DetailVersionVisit.series(gateOpen: true, userEnabled: true, isXtream: true).isOperating)
        #expect(DetailDirectoryVisit(gateOpen: true, userEnabled: true, isM3U: true).isOperating)
        // Die übrigen Bedingungen gelten bei angeschalteter Naht unverändert.
        #expect(!DetailVersionVisit(kind: .vod, gateOpen: false, userEnabled: true).isOperating, "Tor zu")
        #expect(!DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: false).isOperating, "Schalter aus")
        #expect(!DetailVersionVisit.series(gateOpen: true, userEnabled: true, isXtream: false).isOperating, "keine Xtream-Quelle")
        #expect(!DetailDirectoryVisit(gateOpen: true, userEnabled: true, isM3U: false).isOperating, "keine M3U-Quelle")
    }

    @Test func nurFilmeUndNurMitOffenemToerUndSchalterArbeiten() {
        #expect(!visit(kind: .series).isOperating)
        #expect(!visit(gate: false).isOperating)
        #expect(!visit(user: false).isOperating)
        #expect(visit().isOperating)
    }

    // MARK: - D1 bis D3: die Darstellung

    private func present(_ deck: TitleVersionDeck, entry: String = "a", shown: String) -> DetailVersionPresentation? {
        DetailVersionPresentation.make(
            deck: deck, entryStreamID: entry, shownStreamID: shown,
            token: DetailVersionToken(visit: 0, run: 1, stamp: stamp()), preferredLanguages: ["de-DE"],
            locale: Locale(identifier: "de_DE")
        )
    }

    @Test func d1ReihenfolgeBleibtUeberWechselStabil() {
        let current = deck(["a", "b", "c"])
        let fromA = present(current, shown: "a")
        let fromB = present(current, shown: "b")
        let fromC = present(current, shown: "c")
        #expect(fromA?.options.map(\.id) == ["a", "b", "c"])
        #expect(fromB?.options.map(\.id) == fromA?.options.map(\.id))
        #expect(fromC?.options.map(\.id) == fromA?.options.map(\.id))
        #expect(fromB?.options.filter(\.isSelected).map(\.id) == ["b"], "genau die gezeigte Fassung ist gewählt")
        #expect(fromB?.activeTitle == fromB?.options.first(where: \.isSelected)?.title)
    }

    @Test func d2EineFassungOhneKnopf() {
        #expect(present(deck(["a"]), shown: "a") == nil)
    }

    @Test func d2GezeigteFassungNichtImDeckErgibtKeineDarstellung() {
        #expect(present(deck(["a", "b"]), shown: "z") == nil)
    }

    @Test func d3EtikettenKommenNurAusDemDeck() throws {
        let current = deck(["a", "b"])
        let presentation = try #require(present(current, shown: "a"))
        #expect(presentation.options.count == current.versions.count, "ein Eintrag je Fassung des Decks, keiner mehr")
        let categories = Set(current.versions.compactMap(\.groupTitle))
        for option in presentation.options {
            if let subtitle = option.subtitle { #expect(categories.contains(subtitle), "Untertitel ist die Kategorie einer Deck-Zeile") }
        }
        #expect(presentation.options.allSatisfy { !$0.title.contains("Film ") }, "Kurzform statt Rohname der Zeile")
    }

    @Test func dieDarstellungTraegtDenToken() {
        let token = DetailVersionToken(visit: 3, run: 7, stamp: stamp(revision: 2))
        let made = DetailVersionPresentation.make(
            deck: deck(["a", "b"]), entryStreamID: "a", shownStreamID: "a", token: token, preferredLanguages: ["de-DE"],
            locale: Locale(identifier: "de_DE")
        )
        #expect(made?.token == token)
    }
}
