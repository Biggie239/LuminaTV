import Testing
import Foundation
@testable import IPTVSync

/// B-908 P3: `TitleLedger` (Plan §21.3 D mit den Ergänzungen aus §21.9, Nutzerentscheid U4) als reine
/// Funktion — je Fall des Alphabets E10 („Nutzerzeilen“) ein Test.
@Suite struct TitleLedgerTests {
    private static func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }

    private func row(
        _ stream: String, key: String? = "t:1", season: Int? = nil, episode: Int? = nil, parent: String? = nil,
        finished: Bool = false, hidden: Bool = false, updated: TimeInterval = 0, position: Double = 100
    ) -> TitleLedgerRow {
        TitleLedgerRow(
            streamID: stream, titleKey: key, seasonNumber: season, episodeNumber: episode,
            parentSeriesStreamID: parent, finished: finished, hiddenFromContinueWatching: hidden,
            updatedAt: Self.t(updated), positionSeconds: position, durationSeconds: 6000
        )
    }

    private func evaluate(
        _ rows: [TitleLedgerRow], episode: TitleEpisode? = nil, member: @escaping (TitleLedgerStream) -> Bool = { _ in true }
    ) -> TitleLedgerResult {
        TitleLedger.evaluate(streams: TitleLedger.streams(from: rows), episode: episode, isMember: member)
    }

    // MARK: - E10: Duplikate

    @Test func duplikateEinesStreamsFaltenZuEinemStreamUndLiefernAlleZeilenAlsSchreibziel() {
        let older = row("a", updated: 1, position: 100), newer = row("a", updated: 5, position: 900)
        let result = evaluate([older, newer])
        #expect(result.members.map(\.streamID) == ["a"])
        #expect(result.authoritative?.id == newer.id, "der jüngere Duplikat-Stand gewinnt über alle Duplikate")
        #expect(Set(result.writeRowIDs) == [older.id, newer.id], "geschrieben wird auf alle Duplikate")
    }

    @Test func altesFertigMarkerDuplikatSchlaegtJuengereReaktivierungNicht() {
        let finished = row("a", finished: true, updated: 1)
        let reactivated = row("a", finished: false, updated: 9)
        let result = evaluate([finished, reactivated])
        #expect(result.authoritative?.id == reactivated.id)
        #expect(!result.seen)
    }

    /// Fehlende Stempel und jüngere Reaktivierung in einem Fall. Der jüngere
    /// Datensatz trägt weder Kennung noch Folgenmerkmale; er wird über die aus dem Altstand gefalteten
    /// Merkmale zugerechnet, gewinnt als jüngster Stand, und beide Zeilen sind Schreibziel.
    @Test func reaktivierungOhneStempelGewinntUeberGefalteteMerkmaleGegenAltenFertigmarker() {
        let finished = row("a", key: "t:1", season: 1, episode: 2, finished: true, updated: 1)
        let reactivated = row("a", key: nil, season: nil, episode: nil, finished: false, updated: 9)
        let result = evaluate([finished, reactivated], episode: TitleEpisode(season: 1, number: 2)) {
            $0.titleKey == .value("t:1")
        }
        #expect(result.members.map(\.streamID) == ["a"])
        #expect(result.authoritative?.id == reactivated.id)
        #expect(!result.seen)
        #expect(Set(result.writeRowIDs) == [finished.id, reactivated.id])
    }

    @Test func gleichstandEntscheidetNachAusblendenDannFertigDannPosition() {
        let base = row("a", updated: 3)
        var hidden = base; hidden.id = UUID(); hidden.hiddenFromContinueWatching = true
        var finished = base; finished.id = UUID(); finished.finished = true
        var further = base; further.id = UUID(); further.positionSeconds = 500
        #expect(TitleLedger.isPreferred(hidden, over: base))
        #expect(TitleLedger.isPreferred(finished, over: base))
        #expect(TitleLedger.isPreferred(further, over: base))
        #expect(!TitleLedger.isPreferred(base, over: further))
    }

    // MARK: - E10: Kennung

    @Test func teilgestempelteDuplikateErgebenDieKennung() {
        let stamped = row("a", key: "t:1"), empty = row("a", key: nil)
        let stream = TitleLedger.streams(from: [stamped, empty])[0]
        #expect(stream.titleKey == .value("t:1"))
        #expect(evaluate([stamped, empty]).members.count == 1)
    }

    @Test func leereKennungZaehltAlsNichtGesetzt() {
        let stream = TitleLedger.streams(from: [row("a", key: ""), row("a", key: nil)])[0]
        #expect(stream.titleKey == .unset)
    }

    @Test func widerspruechlicheKennungenUnterDuplikatenSindOffenUndNieMitglied() {
        let rows = [row("a", key: "t:1"), row("a", key: "t:2")]
        let stream = TitleLedger.streams(from: rows)[0]
        #expect(stream.titleKey == .open)
        var asked = false
        let result = evaluate(rows) { _ in asked = true; return true }
        #expect(result.members.isEmpty)
        #expect(!asked, "ein offener Stream erreicht die Zurechnung gar nicht")
        #expect(result.authoritative == nil && result.writeRowIDs.isEmpty)
    }

    // MARK: - E10: Elternkennung (U2, §21.9)

    @Test func widerspruechlicheElternkennungenUnterDuplikatenSindOffen() {
        let rows = [row("e1", parent: "P1"), row("e1", parent: "P2")]
        #expect(TitleLedger.streams(from: rows)[0].parentSeriesStreamID == .open)
        #expect(evaluate(rows).members.isEmpty)
    }

    @Test func gleicheElternkennungUndTeilweiseLeereDuplikateErgebenDenWert() {
        let rows = [row("e1", parent: "P1"), row("e1", parent: nil), row("e1", parent: "P1")]
        #expect(TitleLedger.streams(from: rows)[0].parentSeriesStreamID == .value("P1"))
    }

    // MARK: - E10: Staffel und Folge nur aus zusammengehörigem Beleg

    @Test func staffelUndFolgeAusEinemBelegWerdenUebernommen() {
        let stream = TitleLedger.streams(from: [row("a", season: 1, episode: 2), row("a", season: 1, episode: 2)])[0]
        #expect(stream.episode == .value(TitleEpisode(season: 1, number: 2)))
    }

    @Test func nieAusZweiTeilbelegenZusammensetzen() {
        let rows = [row("a", season: 1, episode: nil), row("a", season: nil, episode: 2)]
        let stream = TitleLedger.streams(from: rows)[0]
        #expect(stream.episode == .unset, "(1, ?) und (?, 2) ergeben nie 1/2")
        #expect(evaluate(rows, episode: TitleEpisode(season: 1, number: 2)).members.isEmpty)
    }

    @Test func teilbelegGegenPaarMachtDieFolgeOffenWennErWiderspricht() {
        let agree = TitleLedger.streams(from: [row("a", season: 1, episode: 2), row("a", season: 1, episode: nil)])[0]
        #expect(agree.episode == .value(TitleEpisode(season: 1, number: 2)))
        let clash = TitleLedger.streams(from: [row("a", season: 1, episode: 2), row("a", season: 2, episode: nil)])[0]
        #expect(clash.episode == .open)
        let clashNumber = TitleLedger.streams(from: [row("a", season: 1, episode: 2), row("a", season: nil, episode: 3)])[0]
        #expect(clashNumber.episode == .open)
    }

    @Test func zweiVerschiedenePaareUnterDuplikatenSindOffen() {
        let stream = TitleLedger.streams(from: [row("a", season: 1, episode: 2), row("a", season: 1, episode: 3)])[0]
        #expect(stream.episode == .open)
    }

    @Test func zeileOhneNummernVomAltenBuildGehoertNurZumTitelNichtZuEinerFolge() {
        let old = row("a", key: nil, season: nil, episode: nil)
        #expect(evaluate([old], episode: TitleEpisode(season: 1, number: 2)).members.isEmpty)
        #expect(evaluate([old], episode: nil).members.map(\.streamID) == ["a"], "Film: keine Folge gefragt")
    }

    @Test func gefragteFolgeFiltertAndereFolgenAus() {
        let wanted = row("a", season: 1, episode: 2), other = row("b", season: 1, episode: 3)
        let result = evaluate([wanted, other], episode: TitleEpisode(season: 1, number: 2))
        #expect(result.members.map(\.streamID) == ["a"])
    }

    // MARK: - Zurechnung je Stream und Titelstand

    @Test func zurechnungFragtJeStreamNichtJeZeile() {
        var calls: [String] = []
        let rows = [row("a"), row("a"), row("b")]
        _ = evaluate(rows) { stream in calls.append(stream.streamID); return true }
        #expect(calls.sorted() == ["a", "b"])
    }

    @Test func nichtMitgliederBeeinflussenDenTitelstandNicht() {
        let mine = row("a", updated: 1), foreign = row("b", updated: 99)
        let result = evaluate([mine, foreign]) { $0.streamID == "a" }
        #expect(result.authoritative?.id == mine.id)
        #expect(result.writeRowIDs == [mine.id])
    }

    @Test func ohneMitgliedGibtEsKeinenStandUndNichtGesehen() {
        let result = evaluate([row("a")]) { _ in false }
        #expect(result.authoritative == nil && !result.seen && !result.hiddenFromContinueWatching)
    }

    // MARK: - U4: „gesehen“ = jüngster Stand entscheidet

    @Test func gesehenAufTitelebeneEntscheidetDerJuengsteStand() {
        let olderFinished = row("a", finished: true, updated: 1), newerRunning = row("b", finished: false, updated: 5)
        #expect(!evaluate([olderFinished, newerRunning]).seen, "ältere fertige Fassung macht den Titel nicht gesehen")
        let olderRunning = row("a", finished: false, updated: 1), newerFinished = row("b", finished: true, updated: 5)
        #expect(evaluate([olderRunning, newerFinished]).seen)
    }

    @Test func ausgeblendetGiltNachDemJuengstenStand() {
        let older = row("a", hidden: true, updated: 1), newer = row("b", hidden: false, updated: 5)
        #expect(!evaluate([older, newer]).hiddenFromContinueWatching)
        #expect(evaluate([older]).hiddenFromContinueWatching)
    }
}
