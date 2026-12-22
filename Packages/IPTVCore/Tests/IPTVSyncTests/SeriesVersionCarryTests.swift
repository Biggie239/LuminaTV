import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4c-1 (Plan §26.8, Entscheide F1/F2 aus §26.16): die Übernahme der Staffel und der Zielfolge beim Wechsel der
/// Fassung einer Xtream-Serie, K1 bis K8 und die Hilfen dazu. Rein: nur Zahlen, nie Zustand der alten Seite.
@Suite struct SeriesVersionCarryTests {
    private typealias Episode = SeriesEpisodeProgressResolver.Episode

    /// Staffel 1 mit zwei, Staffel 2 mit drei Folgen. Die Kennungen unterscheiden sich je Fassung nur durch das Präfix.
    private func episodes(prefix: String = "b", seasons: [Int] = [1, 2]) -> [Episode] {
        var result: [Episode] = []
        for season in seasons {
            let count: Int = season == 1 ? 2 : 3
            for number in 1...count {
                result.append(Episode(
                    streamID: prefix + String(season) + String(number), seasonLabel: "Staffel " + String(season),
                    seasonNumber: season, episodeLabel: "Folge " + String(number), episodeNumber: number
                ))
            }
        }
        return result
    }

    private func carry(
        season: Int? = 2, target: (Int, Int)? = (2, 2), revision: Int = 4
    ) -> SeriesVersionCarry {
        SeriesVersionCarry(
            seasonNumber: season,
            targetEpisode: target.map { SeriesVersionCarry.EpisodeNumber(season: $0.0, episode: $0.1) },
            lockRevision: revision
        )
    }

    private func snapshot(
        _ streamID: String, position: Double = 600, duration: Double = 1_800, finished: Bool = false, at time: Double = 100
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: streamID, sourceID: UUID(), kind: .series, positionSeconds: position, durationSeconds: duration,
            updatedAt: Date(timeIntervalSince1970: time), finished: finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }

    // MARK: - K1 bis K3: Staffel

    @Test func k1StaffelVorhandenErgibtIhrEtikettAusDerFolgeNichtAusDemText() {
        let list = episodes()
        // Das Etikett der Zielfassung kann anders lauten als das der Quelle: Maßgeblich ist die Nummer.
        let renamed = list.map {
            Episode(
                streamID: $0.streamID, seasonLabel: "Season \($0.seasonNumber ?? 0)", seasonNumber: $0.seasonNumber,
                episodeLabel: $0.episodeLabel, episodeNumber: $0.episodeNumber
            )
        }
        #expect(SeriesVersionCarryResolution.seasonLabel(for: carry(), episodes: renamed) == "Season 2")
    }

    @Test func k2StaffelFehltErgibtKeinEtikettUndDieKetteDesResolversGilt() {
        let list = episodes(seasons: [1])
        #expect(SeriesVersionCarryResolution.seasonLabel(for: carry(season: 2), episodes: list) == nil)
        // Beim direkten Öffnen: Staffel der Folge, auf die der Knopf zielt, sonst die erste.
        let normal = SeriesEpisodeProgressResolver.resolve(episodes: list, snapshots: [:])
        #expect(normal.initialSeasonLabel == "Staffel 1")
    }

    @Test func k3FlacheListeOhneStaffelnummerNimmtNichtsUeber() {
        let flat = (1...3).map {
            Episode(streamID: "f\($0)", seasonLabel: "Folgen", seasonNumber: nil, episodeLabel: "Folge \($0)", episodeNumber: $0)
        }
        #expect(SeriesVersionCarryResolution.seasonLabel(for: carry(), episodes: flat) == nil)
        #expect(SeriesVersionCarryResolution.targetEpisode(for: carry(), episodes: flat) == nil)
        #expect(SeriesVersionCarryResolution.seasonLabel(for: carry(season: nil), episodes: episodes()) == nil)
        // Erfassen: Eine flache Liste ohne Nummern ergibt nichts zum Mitnehmen.
        #expect(SeriesVersionCarryResolution.capture(
            episodes: flat, selectedSeasonLabel: nil, buttonEpisode: flat[0], received: nil, lockRevision: 1
        ) == nil)
    }

    // MARK: - K4 bis K6: Zielfolge

    @Test func k4ZielfolgeEindeutigWirdGefunden() {
        let target = SeriesVersionCarryResolution.targetEpisode(for: carry(target: (2, 3)), episodes: episodes())
        #expect(target?.streamID == "b23", "Maßgeblich sind Staffel und Nummer, nicht die Folgen-Kennung")
    }

    @Test func k5ZielfolgeMehrdeutigErgibtKeinZiel() {
        var list = episodes()
        list.append(Episode(
            streamID: "dopp", seasonLabel: "Staffel 2", seasonNumber: 2, episodeLabel: "Folge 2", episodeNumber: 2
        ))
        #expect(SeriesVersionCarryResolution.targetEpisode(for: carry(target: (2, 2)), episodes: list) == nil)
    }

    @Test func k6ZielfolgeFehltErgibtKeinZiel() {
        #expect(SeriesVersionCarryResolution.targetEpisode(for: carry(target: (2, 9)), episodes: episodes()) == nil)
        #expect(SeriesVersionCarryResolution.targetEpisode(for: carry(target: (5, 1)), episodes: episodes()) == nil)
        #expect(SeriesVersionCarryResolution.targetEpisode(for: carry(target: nil), episodes: episodes()) == nil)
    }

    // MARK: - K7: eigener Stand der Zielfolge (F2)

    @Test func k7EigenerTeilstandDerZielfolgeErgibtFortsetzen() {
        let list = episodes()
        let base = SeriesEpisodeProgressResolver.resolve(episodes: list, snapshots: [:])
        let target = list[3]   // Staffel 2, Folge 2
        let result = SeriesEpisodeProgressResolver.retargeted(
            base, to: target, snapshots: [target.streamID: snapshot(target.streamID, position: 600, duration: 1_800)]
        )
        #expect(result.cta == .init(episode: target, action: .resume, remainingSeconds: 1_200))
        #expect(result.initialSeasonLabel == "Staffel 2")
        #expect(result.rows == base.rows, "nur das Ziel ändert sich")
    }

    @Test func k7OhneEigenenStandBeginntDieZielfolgeVonVorn() {
        let list = episodes()
        let base = SeriesEpisodeProgressResolver.resolve(episodes: list, snapshots: [:])
        let result = SeriesEpisodeProgressResolver.retargeted(base, to: list[3], snapshots: [:])
        #expect(result.cta == .init(episode: list[3], action: .play, remainingSeconds: nil))
        #expect(result.cta?.action.playbackResumePolicy == .fromStart)
    }

    @Test func k7BeendeteZielfolgeFuehrtZurNaechstenNichtBeendeten() {
        let list = episodes()
        let base = SeriesEpisodeProgressResolver.resolve(episodes: list, snapshots: [:])
        let done = [list[3].streamID: snapshot(list[3].streamID, position: 1_800, finished: true)]
        let result = SeriesEpisodeProgressResolver.retargeted(base, to: list[3], snapshots: done)
        #expect(result.cta == .init(episode: list[4], action: .play, remainingSeconds: nil))
    }

    @Test func k7BeendeteLetzteZielfolgeLaesstBsNormaleRegelStehen() {
        let list = episodes()
        let done = [list[4].streamID: snapshot(list[4].streamID, position: 1_800, finished: true)]
        let base = SeriesEpisodeProgressResolver.resolve(episodes: list, snapshots: done)
        let result = SeriesEpisodeProgressResolver.retargeted(base, to: list[4], snapshots: done)
        #expect(result == base)
    }

    @Test func k7UnbekannteFolgeLaesstDasErgebnisUnveraendert() {
        let base = SeriesEpisodeProgressResolver.resolve(episodes: episodes(), snapshots: [:])
        let stranger = Episode(streamID: "x", seasonLabel: "Staffel 9", seasonNumber: 9, episodeLabel: "Folge 1", episodeNumber: 1)
        #expect(SeriesEpisodeProgressResolver.retargeted(base, to: stranger, snapshots: [:]) == base)
    }

    // MARK: - K8: Sperrzähler (S5)

    @Test func k8SperrzaehlerUngleichVerwirftDieUebernahme() {
        #expect(SeriesVersionCarryResolution.applicable(carry(revision: 4), lockRevision: 4) == carry(revision: 4))
        #expect(SeriesVersionCarryResolution.applicable(carry(revision: 4), lockRevision: 5) == nil)
        #expect(SeriesVersionCarryResolution.applicable(nil, lockRevision: 5) == nil)
    }

    // MARK: - Erfassen

    @Test func erfassenNimmtSichtbareStaffelUndKnopfzielAusDenFolgenNichtAusDemText() {
        let list = episodes()
        // Der Knopf zielt auf Staffel 1 Folge 2, sichtbar ist Staffel 2 (beides kann schon in A verschieden sein, A4).
        let captured = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: "Staffel 2", buttonEpisode: list[1], received: nil, lockRevision: 7
        )
        #expect(captured == carry(season: 2, target: (1, 2), revision: 7))
    }

    @Test func erfassenEinerStaffelZeigtAlleFolgenAlsSichtbar() {
        let list = episodes(seasons: [3])
        let captured = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: nil, buttonEpisode: nil, received: nil, lockRevision: 1
        )
        #expect(captured?.seasonNumber == 3)
        #expect(captured?.targetEpisode == nil)
    }

    @Test func ohneGeladeneFolgenReichtDieSeiteDieEmpfangeneUebernahmeUnveraendertWeiter() {
        let received = carry(season: 3, target: (3, 1), revision: 9)
        #expect(SeriesVersionCarryResolution.capture(
            episodes: [], selectedSeasonLabel: nil, buttonEpisode: nil, received: received, lockRevision: 12
        ) == received)
        #expect(SeriesVersionCarryResolution.capture(
            episodes: [], selectedSeasonLabel: nil, buttonEpisode: nil, received: nil, lockRevision: 12
        ) == nil)
    }

    @Test func eineGeladeneListeErsetztDieEmpfangeneUebernahme() {
        let list = episodes()
        let received = carry(season: 1, target: (1, 1), revision: 1)
        let captured = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: "Staffel 2", buttonEpisode: list[2], received: received, lockRevision: 2
        )
        #expect(captured == carry(season: 2, target: (2, 1), revision: 2))
    }
}
