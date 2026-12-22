import Testing
import Foundation
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, EV1 bis EV7): `TitleLedger.evaluateEpisodes` — der Titelstand je Folge als reine Funktion.
@Suite struct TitleLedgerEpisodesTests {
    private static func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }

    private func row(
        _ stream: String, key: String? = "t:1", season: Int? = 1, episode: Int? = 1, parent: String? = nil,
        finished: Bool = false, updated: TimeInterval = 0, position: Double = 100
    ) -> TitleLedgerRow {
        TitleLedgerRow(
            streamID: stream, titleKey: key, seasonNumber: season, episodeNumber: episode,
            parentSeriesStreamID: parent, finished: finished, updatedAt: Self.t(updated),
            positionSeconds: position, durationSeconds: 3000
        )
    }

    private func evaluate(
        _ rows: [TitleLedgerRow], member: (TitleLedgerStream, TitleEpisode) -> Bool = { _, _ in true }
    ) -> [TitleEpisode: TitleLedgerRow] {
        TitleLedger.evaluateEpisodes(streams: TitleLedger.streams(from: rows), isMember: member)
    }

    @Test func ev1JePaarGewinntDerJuengsteStand() {
        let older = row("a", season: 1, episode: 1, updated: 1)
        let newer = row("b", season: 1, episode: 1, updated: 5)
        let other = row("c", season: 1, episode: 2, updated: 2)
        let result = evaluate([older, newer, other])
        #expect(result.count == 2)
        #expect(result[TitleEpisode(season: 1, number: 1)]?.id == newer.id)
        #expect(result[TitleEpisode(season: 1, number: 2)]?.id == other.id)
    }

    @Test func ev2TeilbelegungErgibtNieEinGemischtesPaar() {
        // Zwei Streams, je ein halbes Paar.
        let seasonOnly = row("a", season: 1, episode: nil)
        let numberOnly = row("b", season: nil, episode: 2)
        #expect(evaluate([seasonOnly, numberOnly]).isEmpty, "(1, ?) und (?, 2) ergeben nie (1, 2)")
        // Ein Stream mit zwei Duplikaten, je ein halbes Paar: auch hier kein zusammengesetztes Paar.
        let dupSeason = row("c", season: 1, episode: nil), dupNumber = row("c", season: nil, episode: 2)
        #expect(evaluate([dupSeason, dupNumber]).isEmpty, "Duplikate setzen kein Paar aus Teilen zusammen")
        // Positivprobe: ein vollständiges Paar derselben Bühne zählt.
        let full = row("d", season: 1, episode: 2)
        #expect(evaluate([seasonOnly, numberOnly, dupSeason, dupNumber, full])[TitleEpisode(season: 1, number: 2)]?.id == full.id)
    }

    @Test func ev3OffeneKennungOderElternserieErreichtDieZurechnungNie() {
        let openKey = [row("a", key: "t:1"), row("a", key: "t:2")]          // Duplikate widersprechen: offen
        let openParent = [row("b", parent: "P1"), row("b", parent: "P2")]
        let good = row("c")
        var asked: [String] = []
        let result = evaluate(openKey + openParent + [good]) { stream, _ in
            asked.append(stream.streamID)
            return true
        }
        #expect(asked == ["c"], "nur der Stream ohne offenes Merkmal wird gefragt")
        #expect(result[TitleEpisode(season: 1, number: 1)]?.id == good.id)
    }

    @Test func ev4DuplikateWerdenVorDerZurechnungGefaltet() {
        // Der ältere Duplikat-Datensatz trägt das Paar und „fertig“, der jüngere weder Paar noch Kennung.
        let old = row("a", season: 1, episode: 4, finished: true, updated: 1)
        let young = row("a", key: nil, season: nil, episode: nil, finished: false, updated: 9)
        let result = evaluate([old, young]) { $0.titleKey == .value("t:1") && $1 == TitleEpisode(season: 1, number: 4) }
        let winner = result[TitleEpisode(season: 1, number: 4)]
        #expect(winner?.id == young.id, "der jüngste Duplikat-Stand gewinnt über alle Duplikate; Merkmale aus der Faltung")
        #expect(winner?.finished == false)
    }

    @Test func ev5StreamOhnePaarFaelltHeraus() {
        var asked = 0
        let result = evaluate([row("a", season: nil, episode: nil), row("b", season: 3, episode: 3)]) { _, _ in
            asked += 1
            return true
        }
        #expect(result.keys.map(\.season) == [3])
        #expect(asked == 1, "auch die Zurechnung wird für den Stream ohne Paar nie gefragt")
    }

    @Test func ev6GleichstandFolgtIsPreferred() {
        let plain = row("a", updated: 3)
        let finished = row("b", finished: true, updated: 3)
        let result = evaluate([plain, finished])
        #expect(result[TitleEpisode(season: 1, number: 1)]?.id == finished.id, "gleicher Zeitstempel: fertig vor offen")
        #expect(TitleLedger.isPreferred(finished, over: plain))
    }

    @Test func ev7ZurechnungWirdJeStreamHoechstensEinmalGefragt() {
        // 500 Streams auf 400 Paaren: Die ersten 100 Paare tragen zwei Streams.
        let rows = (0..<500).map { index in
            row("s\(index)", season: 1, episode: index % 400 + 1, updated: Double(index))
        }
        var asked: [String: Int] = [:]
        var wrongPair = 0
        let result = evaluate(rows) { stream, pair in
            asked[stream.streamID, default: 0] += 1
            if stream.episode != .value(pair) { wrongPair += 1 }
            return true
        }
        #expect(wrongPair == 0, "gefragt wird nur mit dem eigenen Paar")
        #expect(result.count == 400)
        #expect(asked.count == 500 && asked.values.allSatisfy { $0 == 1 }, "jeder Stream genau einmal")
        let pair = TitleEpisode(season: 1, number: 1)
        #expect(result[pair]?.streamID == "s400", "im Paar (1, 1) gewinnt der jüngere von s0 und s400")
    }
}
