import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4c-2 (Plan §26.8, sinngemäß VS1 bis VS6): die reinen App-Typen der M3U-Serien-Fassungswahl —
/// `DetailDirectoryVisit`, `DetailVersionChoice.resolve(directoryDeck:…)` und `DetailVersionPresentation.make(directoryDeck:…)`.
@Suite struct DirectoryVersionPureHostedTests {
    private let source = UUID()

    private func row(_ key: String, group: String? = "G", title: String? = nil) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: source, groupTitle: group, seriesKey: key, displayTitle: title ?? "Serie \(key)", logoURL: nil,
            episodeCount: 3, titleKey: "n:serie|2020"
        )
    }

    private func ref(_ key: String, group: String? = "G") -> SeriesDirectoryRef {
        SeriesDirectoryRef(sourceID: source, groupTitle: group, seriesKey: key)
    }

    private func visit(
        gate: Bool = true, user: Bool = true, m3u: Bool = true, platform: Bool = true
    ) -> DetailDirectoryVisit {
        DetailDirectoryVisit(gateOpen: gate, userEnabled: user, isM3U: m3u, platformAllows: platform).bound(to: row("a"))
    }

    private func carry(_ season: Int = 2, revision: Int = 3) -> SeriesVersionCarry {
        SeriesVersionCarry(seasonNumber: season, targetEpisode: .init(season: season, episode: 1), lockRevision: revision)
    }

    /// `switchTo` verändert den Wert; im `#expect` darf nichts mutiert werden.
    private func change(
        _ visit: inout DetailDirectoryVisit, _ row: CachedSeriesSnapshot, entry: CachedSeriesSnapshot, number: Int,
        carry: SeriesVersionCarry? = nil
    ) -> Bool {
        visit.switchTo(row, entry: entry, visit: number, carry: carry)
    }

    private func stamp(revision: Int = 0) -> TitleDeckStamp {
        TitleDeckStamp(entry: .directory(ref("a")), revision: revision, catalogEpoch: 0)
    }

    private func deck(_ keys: [String], entry: String = "a") -> SeriesDirectoryDeck {
        SeriesDirectoryDeck(entry: ref(entry), titleKey: "n:serie|2020", generation: nil, versions: keys.map { row($0) })
    }

    @Test func vs1BesitzerDerGewechseltenFassungIstDerEinstieg() {
        var current = visit()
        #expect(change(&current, row("b"), entry: row("a"), number: 0, carry: carry()))
        #expect(current.shown(for: row("a")).seriesKey == "b")
        #expect(current.carry(for: row("a")) == carry())
        #expect(current.shown(for: row("x")).seriesKey == "x", "andere Hülle: kein Wechsel")
        #expect(current.carry(for: row("x")) == nil && !current.hasSwitched(for: row("x")))
        var other = current
        #expect(!change(&other, row("c"), entry: row("x"), number: 1), "Rückruf eines anderen Einstiegs")
    }

    @Test func vs2UebernahmeGiltNurFuerDieGewechselteFassung() {
        var current = visit()
        #expect(current.carry(for: row("a")) == nil && !current.hasSwitched(for: row("a")))
        _ = current.switchTo(row("b"), entry: row("a"), visit: 0, carry: carry())
        #expect(current.hasSwitched(for: row("a")) && current.number == 1)
        var bare = visit()
        _ = bare.switchTo(row("b"), entry: row("a"), visit: 0, carry: nil)
        #expect(bare.carry(for: row("a")) == nil && bare.hasSwitched(for: row("a")))
    }

    @Test func vs3AZuBZuATraegtDieUebernahmeVonBUndZaehltDieBesuchsnummer() {
        var current = visit()
        _ = current.switchTo(row("b"), entry: row("a"), visit: 0, carry: carry(2))
        #expect(change(&current, row("a"), entry: row("a"), number: 1, carry: carry(5)))
        #expect(current.shown(for: row("a")).seriesKey == "a")
        #expect(current.carry(for: row("a")) == carry(5))
        #expect(!change(&current, row("b"), entry: row("a"), number: 1), "veraltete Besuchsnummer")
    }

    @Test func vs3FremdeQuelleUndEigeneFassungWerdenAbgelehnt() {
        var current = visit()
        let foreign = CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: "G", seriesKey: "b", displayTitle: "Fremd", logoURL: nil, episodeCount: 1
        )
        #expect(!change(&current, foreign, entry: row("a"), number: 0))
        #expect(!change(&current, row("a"), entry: row("a"), number: 0), "nicht die eigene")
        #expect(current.number == 0 && current.switched == nil)
    }

    @Test func vs4GleicherSeriesKeyInAndererGruppeIstEineAndereFassung() {
        var current = visit()
        #expect(change(&current, row("a", group: "Englisch"), entry: row("a"), number: 0))
        #expect(current.shown(for: row("a")).groupTitle == "Englisch")
        #expect(DetailDirectoryVisit.menuID(ref("a")) != DetailDirectoryVisit.menuID(ref("a", group: "Englisch")))
        #expect(DetailDirectoryVisit.menuID(ref("a", group: nil)) == DetailDirectoryVisit.menuID(ref("a", group: "")))
    }

    @Test func vs5ChoiceGiltNurMitBesuchLaufStempelMitgliedschaftUndOffenemTor() {
        let current = deck(["a", "b", "c"])
        let token = DetailVersionToken(visit: 0, run: 1, stamp: stamp())
        let choice = DetailVersionChoice(streamID: DetailDirectoryVisit.menuID(ref("b")), token: token)
        func resolve(
            _ choice: DetailVersionChoice, deck: SeriesDirectoryDeck? = current, run: Int = 1, stamp: TitleDeckStamp? = nil,
            visit: Int = 0, shown: SeriesDirectoryRef? = nil, gate: Bool = true
        ) -> CachedSeriesSnapshot? {
            choice.resolve(
                directoryDeck: deck, current: DetailVersionToken(visit: visit, run: run, stamp: stamp ?? self.stamp()),
                shown: shown ?? ref("a"), gateOpen: gate
            )
        }
        #expect(resolve(choice)?.seriesKey == "b")
        #expect(resolve(choice, run: 2) == nil, "neuer Deck-Lauf")
        #expect(resolve(choice, stamp: stamp(revision: 1)) == nil, "Stempel geändert")
        #expect(resolve(choice, visit: 1) == nil, "A→B→A")
        #expect(resolve(choice, gate: false) == nil, "Lese-Tor zu")
        #expect(resolve(choice, deck: nil) == nil, "kein Deck")
        #expect(resolve(choice, shown: ref("b")) == nil, "die eigene Fassung")
        #expect(resolve(choice, shown: ref("fremd")) == nil, "gezeigte Fassung nicht im Deck")
        #expect(resolve(DetailVersionChoice(streamID: "z", token: token)) == nil, "nicht im Deck")
        #expect(resolve(choice, deck: deck(["a", "b"], entry: "x")) == nil, "Deck eines anderen Einstiegs")
        let otherGroup = DetailVersionChoice(streamID: DetailDirectoryVisit.menuID(ref("b", group: "H")), token: token)
        #expect(resolve(otherGroup) == nil, "gleicher seriesKey in anderer Gruppe ist eine andere Kennung")
    }

    @Test func vs6PlatformNahtAusNichtM3UGeschlossenesTorUndSchalterSindNieAn() {
        #expect(!visit(platform: false).isOperating)
        #expect(!visit(m3u: false).isOperating)
        #expect(!visit(gate: false).isOperating)
        #expect(!visit(user: false).isOperating)
        #expect(visit().isOperating)
        var off = visit(m3u: false)
        #expect(!change(&off, row("b"), entry: row("a"), number: 0, carry: carry()))
        #expect(off.shown(for: row("a")).seriesKey == "a")
        var unbound = DetailDirectoryVisit(gateOpen: true, userEnabled: true, isM3U: true, platformAllows: true)
        #expect(!change(&unbound, row("b"), entry: row("a"), number: 0), "ohne Bindung wechselt nie")
    }

    @Test func darstellungHaeltReihenfolgeStabilTraegtDenTokenUndSchweigtBeiEinerFassung() throws {
        let token = DetailVersionToken(visit: 0, run: 1, stamp: stamp())
        let two = deck(["a", "b"])
        let first = try #require(DetailVersionPresentation.make(
            directoryDeck: two, entry: ref("a"), shown: ref("a"), token: token, preferredLanguages: ["de"], locale: Locale(identifier: "de")
        ))
        let second = try #require(DetailVersionPresentation.make(
            directoryDeck: two, entry: ref("a"), shown: ref("b"), token: token, preferredLanguages: ["de"], locale: Locale(identifier: "de")
        ))
        #expect(first.options.map(\.id) == second.options.map(\.id), "Reihenfolge stabil über den Wechsel")
        #expect(first.token == token)
        #expect(first.options.first?.id == DetailDirectoryVisit.menuID(ref("a")), "der Einstieg steht zuerst")
        #expect(DetailVersionPresentation.make(directoryDeck: deck(["a"]), entry: ref("a"), shown: ref("a"), token: token) == nil)
        #expect(DetailVersionPresentation.make(directoryDeck: two, entry: ref("a"), shown: ref("fremd"), token: token) == nil)
    }

    @Test func gleicherSeriesKeyInZweiGruppenGibtZweiMenueEintraege() throws {
        let token = DetailVersionToken(visit: 0, run: 1, stamp: stamp())
        let both = SeriesDirectoryDeck(
            entry: ref("a", group: "Deutsch"), titleKey: "n:serie|2020", generation: nil,
            versions: [row("a", group: "Deutsch"), row("a", group: "Englisch")]
        )
        let made = try #require(DetailVersionPresentation.make(
            directoryDeck: both, entry: ref("a", group: "Deutsch"), shown: ref("a", group: "Deutsch"), token: token
        ))
        #expect(Set(made.options.map(\.id)).count == 2)
        #expect(Set(made.options.map { "\($0.title)|\($0.subtitle ?? "")" }).count == 2, "die zwei Fassungen sind im Menü unterscheidbar")
    }
}
