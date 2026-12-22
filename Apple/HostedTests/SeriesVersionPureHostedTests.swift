import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4c-1 (Plan §26.8), die reinen App-Typen der Serien-Fassungswahl: VS1 bis VS6 (`DetailVersionVisit`).
@Suite struct SeriesVersionPureHostedTests {
    private let source = UUID()

    private func row(_ id: String, kind: ChannelKind = .series) -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: id, name: "Serie \(id)", groupTitle: nil, kind: kind, sourceID: source)
    }

    private func visit(
        gate: Bool = true, user: Bool = true, xtream: Bool = true, platform: Bool = true
    ) -> DetailVersionVisit {
        DetailVersionVisit.series(gateOpen: gate, userEnabled: user, isXtream: xtream, platformAllows: platform).bound(to: row("a"))
    }

    /// `switchTo` verändert den Wert; im `#expect` darf nichts mutiert werden.
    private func change(
        _ visit: inout DetailVersionVisit, _ row: CachedChannelSnapshot, entry: CachedChannelSnapshot, number: Int,
        carry: SeriesVersionCarry?
    ) -> Bool {
        visit.switchTo(row, entry: entry, visit: number, carry: carry)
    }

    private func carry(_ season: Int = 2, revision: Int = 3) -> SeriesVersionCarry {
        SeriesVersionCarry(seasonNumber: season, targetEpisode: .init(season: season, episode: 1), lockRevision: revision)
    }

    @Test func vs1BesitzerDerGewechseltenFassungIstDerEinstieg() {
        var current = visit()
        #expect(change(&current, row("b"), entry: row("a"), number: 0, carry: carry()))
        #expect(current.shown(for: row("a")).streamID == "b")
        #expect(current.carry(for: row("a")) == carry())
        // Eine Hülle für einen anderen Einstieg übernimmt weder Fassung noch Übernahme.
        #expect(current.shown(for: row("x")).streamID == "x")
        #expect(current.carry(for: row("x")) == nil)
        #expect(!current.hasSwitched(for: row("x")))
        // Ein Rückruf des Einstiegs „x“ schreibt nichts.
        var other = current
        #expect(!change(&other, row("c"), entry: row("x"), number: 1, carry: carry()))
    }

    @Test func vs2UebernahmeGiltNurFuerDieGewechselteFassung() {
        var current = visit()
        #expect(current.carry(for: row("a")) == nil, "vor dem Wechsel gibt es keine Übernahme")
        #expect(!current.hasSwitched(for: row("a")))
        _ = current.switchTo(row("b"), entry: row("a"), visit: 0, carry: carry())
        #expect(current.hasSwitched(for: row("a")))
        #expect(current.number == 1)
        // Ein Wechsel ohne Übernahme (Fehlerzustand ohne empfangene Übernahme) legt keine ab.
        var bare = visit()
        _ = bare.switchTo(row("b"), entry: row("a"), visit: 0, carry: nil)
        #expect(bare.carry(for: row("a")) == nil && bare.hasSwitched(for: row("a")))
    }

    @Test func vs3AZuBZuATraegtDieUebernahmeVonBUndZaehltDieBesuchsnummer() {
        var current = visit()
        _ = current.switchTo(row("b"), entry: row("a"), visit: 0, carry: carry(2))
        // Zurück auf A: A ist die gezeigte Fassung nicht (B), also ist der Wechsel erlaubt; die Übernahme ist die neue.
        #expect(change(&current, row("a"), entry: row("a"), number: 1, carry: carry(5)))
        #expect(current.shown(for: row("a")).streamID == "a")
        #expect(current.carry(for: row("a")) == carry(5), "die Übernahme von B, nicht die erste")
        #expect(current.hasSwitched(for: row("a")), "auch zurück auf A gilt der Besuch als gewechselt")
        #expect(!change(&current, row("b"), entry: row("a"), number: 1, carry: carry()), "veraltete Besuchsnummer")
    }

    @Test func vs4FehlerzustandReichtDieEmpfangeneUebernahmeWeiter() {
        // Die Seite reicht `versionSwitch.carry` unverändert an `switchTo` (`SeriesVersionCarryResolution.capture`).
        let received = carry(4, revision: 9)
        #expect(SeriesVersionCarryResolution.capture(
            episodes: [], selectedSeasonLabel: nil, buttonEpisode: nil, received: received, lockRevision: 12
        ) == received)
        var current = visit()
        _ = current.switchTo(row("b"), entry: row("a"), visit: 0, carry: received)
        #expect(current.carry(for: row("a")) == received)
    }

    @Test func vs5BevorzugteFolgeGiltNurVorDemErstenWechsel() {
        var current = visit()
        #expect(!current.hasSwitched(for: row("a")), "vorher: bevorzugte Folge gilt")
        _ = current.switchTo(row("b"), entry: row("a"), visit: 0, carry: nil)
        #expect(current.hasSwitched(for: row("a")), "nachher: nie wieder")
        _ = current.switchTo(row("a"), entry: row("a"), visit: 1, carry: nil)
        #expect(current.hasSwitched(for: row("a")), "auch A→B→A bringt die bevorzugte Kennung nicht zurück")
    }

    @Test func vs6PlatformNahtAusUndNichtXtreamUndGeschlossenesTorSindNieAn() {
        #expect(!visit(platform: false).isOperating)
        #expect(!visit(xtream: false).isOperating)
        #expect(!visit(gate: false).isOperating)
        #expect(!visit(user: false).isOperating)
        #expect(visit().isOperating)
        var off = visit(xtream: false)
        #expect(!change(&off, row("b"), entry: row("a"), number: 0, carry: carry()))
        #expect(off.shown(for: row("a")).streamID == "a")
        // Die Fabrik für Serien und der Film-Initialisierer sind getrennt: Serie über den Film-Weg nie an.
        #expect(!DetailVersionVisit(kind: .series, gateOpen: true, userEnabled: true, platformAllows: true).isOperating)
    }

    @Test func derEinstiegDerSerieIstEinSerienEinstieg() {
        #expect(DetailVersionVisit.entryRef(of: row("a")) == .series(sourceID: source, streamID: "a"))
        #expect(DetailVersionVisit.entryRef(of: row("a", kind: .vod)) == .film(sourceID: source, streamID: "a"))
        #expect(DetailVersionVisit.entryRef(of: row("a", kind: .live)) == nil)
    }
}
