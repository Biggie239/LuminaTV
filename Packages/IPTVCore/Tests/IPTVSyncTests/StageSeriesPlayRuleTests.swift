import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-979 PR 3: Welche Folge „Abspielen“ auf einer Serien-Folie der Start-Bühne startet.
@Suite struct StageSeriesPlayRuleTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func episode(_ streamID: String, season: Int?, number: Int?) -> SeriesEpisodeProgressResolver.Episode {
        .init(streamID: streamID, seasonLabel: "S\(season ?? -1)", seasonNumber: season, episodeLabel: "E", episodeNumber: number)
    }

    private func snapshot(
        _ streamID: String, position: Double = 0, duration: Double = 1_200, finished: Bool = false, at offset: TimeInterval = 0
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: streamID, sourceID: UUID(), kind: .series, positionSeconds: position, durationSeconds: duration,
            updatedAt: t0.addingTimeInterval(offset), finished: finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }

    /// Absichtlich durcheinander und mit Lücke (S1 beginnt bei Folge 2) und einem Special.
    private var episodes: [SeriesEpisodeProgressResolver.Episode] {
        [
            episode("s2e1", season: 2, number: 1), episode("sp1", season: 0, number: 1),
            episode("s1e3", season: 1, number: 3), episode("s1e2", season: 1, number: 2), episode("s2e2", season: 2, number: 2)
        ]
    }

    @Test func withoutProgressItStartsWithTheSmallestEpisodeOfTheSmallestSeasonAboveZero() {
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [:])
        #expect(pick?.episode.streamID == "s1e2", "kleinste Staffel ab 1, kleinste Folge (Lücke, Reihenfolge): \(String(describing: pick))")
        #expect(pick?.action == .play)
    }

    @Test func anOpenEpisodeIsResumedAndTheNewestOneWins() {
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [
            "s1e2": snapshot("s1e2", position: 300, at: 10), "s2e1": snapshot("s2e1", position: 600, duration: 1_500, at: 20)
        ])
        #expect(pick?.episode.streamID == "s2e1")
        #expect(pick?.action == .resume)
        #expect(pick?.remainingSeconds == 900)
    }

    @Test func aFinishedEpisodeLeadsToTheNextOne() {
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [
            "s1e2": snapshot("s1e2", position: 1_200, finished: true), "s1e3": snapshot("s1e3", position: 1_200, finished: true)
        ])
        #expect(pick?.episode.streamID == "s2e1", "nach S1F3 kommt die nächste Staffel: \(String(describing: pick))")
        #expect(pick?.action == .play)
    }

    @Test func anEpisodeWatchedToTheEndCountsAsFinishedEvenWithoutTheFlag() {
        // 95 % und mehr bietet keine Startwahl mehr an (`PlaybackStartDecision`): nächste Folge statt Fortsetzen.
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [
            "s1e2": snapshot("s1e2", position: 1_190, duration: 1_200, finished: true)
        ])
        #expect(pick?.episode.streamID == "s1e3")
    }

    @Test func whenTheLastEpisodeIsFinishedThereIsNothingToPlayAndTheDetailOpens() {
        let all = Dictionary(uniqueKeysWithValues: ["s2e1", "s1e3", "s1e2", "s2e2"].enumerated().map {
            ($1, snapshot($1, position: 1_200, finished: true, at: Double($0)))
        })
        // Jüngster Abschluss ist die letzte Folge (S2F2): keine Folge danach.
        #expect(StageSeriesPlayRule.pick(episodes: episodes, snapshots: all) == nil)
    }

    @Test func theNewestActivityWinsOverAnOlderOpenEpisode() {
        // E13: älterer Teilfortschritt in S1F3, zuletzt fertig geschaut S1F2 → die Folge nach dem Abschluss (S1F3), nicht Fortsetzen.
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [
            "s1e3": snapshot("s1e3", position: 300, at: 10), "s1e2": snapshot("s1e2", position: 1_200, finished: true, at: 20)
        ])
        #expect(pick?.episode.streamID == "s1e3" && pick?.action == .play, "\(String(describing: pick))")
        // Umgekehrt: jüngster Abschluss S1F3, ältere offene S1F2 → die Folge nach S1F3.
        let skipping = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [
            "s1e3": snapshot("s1e3", position: 1_200, finished: true, at: 30), "s1e2": snapshot("s1e2", position: 300, at: 5)
        ])
        #expect(skipping?.episode.streamID == "s2e1", "nach dem jüngsten Abschluss, auch wenn S1F2 noch offen ist: \(String(describing: skipping))")
    }

    @Test func theNewestOpenEpisodeIsResumedEvenWithOlderFinishedOnes() {
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: [
            "s1e2": snapshot("s1e2", position: 1_200, finished: true, at: 1), "s1e3": snapshot("s1e3", position: 600, at: 2)
        ])
        #expect(pick?.episode.streamID == "s1e3" && pick?.action == .resume && pick?.remainingSeconds == 600)
    }

    @Test func aFinishedEpisodeInTheMiddleLeadsToTheNextOneAcrossGaps() {
        // S1 beginnt bei Folge 2 (Lücke), zuletzt fertig: S1F2 → S1F3.
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: ["s1e2": snapshot("s1e2", position: 1_200, finished: true)])
        #expect(pick?.episode.streamID == "s1e3")
    }

    @Test func aFewSecondsOfPlaybackAreNoActivity() {
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: ["s2e1": snapshot("s2e1", position: 4)])
        #expect(pick?.episode.streamID == "s1e2" && pick?.action == .play)
    }

    @Test func specialsAreIgnoredEvenWhenTheyHoldProgress() {
        let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: ["sp1": snapshot("sp1", position: 500, at: 99)])
        #expect(pick?.episode.streamID == "s1e2", "Fortschritt in einem Special bestimmt die Wahl nicht: \(String(describing: pick))")
        #expect(pick?.action == .play)
        #expect(StageSeriesPlayRule.pick(episodes: [episode("sp1", season: 0, number: 1)], snapshots: [:]) == nil, "nur Specials: nichts spielbar")
        #expect(StageSeriesPlayRule.pick(episodes: [], snapshots: [:]) == nil)
    }

    @Test func unnumberedEpisodesKeepTheirOrderBehindNumberedOnes() {
        let rows = [episode("b", season: nil, number: nil), episode("a", season: nil, number: nil)]
        #expect(StageSeriesPlayRule.pick(episodes: rows, snapshots: [:])?.episode.streamID == "b", "ohne Nummern gilt die Reihenfolge der Quelle")
        let mixed = rows + [episode("n", season: 1, number: 1)]
        #expect(StageSeriesPlayRule.pick(episodes: mixed, snapshots: [:])?.episode.streamID == "n")
    }

    @Test func xtreamEpisodesTakeTheirOwnSeasonAndSkipEpisodesWithoutAnID() {
        let info = XtreamSeriesInfo(info: nil, seasons: nil, episodesBySeasonNumber: [
            2: [XtreamEpisode(id: 21, episodeNum: 1, title: nil, containerExtension: "mkv", season: nil)],
            1: [
                XtreamEpisode(id: 12, episodeNum: 2, title: nil, containerExtension: nil, season: 1),
                XtreamEpisode(id: nil, episodeNum: 1, title: nil, containerExtension: nil, season: 1),
                XtreamEpisode(id: 99, episodeNum: 1, title: nil, containerExtension: nil, season: 0)
            ]
        ])
        let list = StageSeriesPlayRule.episodes(from: info)
        #expect(list.map(\.streamID) == ["12", "99", "21"])
        #expect(list.map(\.seasonNumber) == [1, 0, 2])
        #expect(StageSeriesPlayRule.pick(episodes: list, snapshots: [:])?.episode.streamID == "12")
    }

    @Test func directoryEpisodesKeepDuplicateStreamIDsApart() {
        let list = StageSeriesPlayRule.episodes(fromDirectory: [
            .init(streamID: "x", season: 1, number: 1), .init(streamID: "x", season: 1, number: 2),
            .init(streamID: "y", season: nil, number: nil)
        ])
        #expect(Set(list.map(\.id)).count == 3)
        #expect(StageSeriesPlayRule.pick(episodes: list, snapshots: [:])?.episode.id == "0/x")
    }

    // MARK: - Prüfung an der Schreibstelle

    @Test func theCaptureAcceptsOnlyTheSameSlideSourceLockAndAClosedPlayer() {
        let source = UUID()
        let capture = StageSeriesPlayCapture(slideID: "a", sourceID: source, lockEpoch: .off)
        let other = ContentLockEpoch(scope: .off, catalog: 1)
        #expect(capture.permits(slideIsActive: true, activeSourceID: source, lockEpoch: .off, isPlayerClosed: true))
        #expect(!capture.permits(slideIsActive: false, activeSourceID: source, lockEpoch: .off, isPlayerClosed: true), "Folie weg")
        #expect(!capture.permits(slideIsActive: true, activeSourceID: UUID(), lockEpoch: .off, isPlayerClosed: true), "andere Quelle")
        #expect(!capture.permits(slideIsActive: true, activeSourceID: nil, lockEpoch: .off, isPlayerClosed: true), "keine Quelle")
        #expect(!capture.permits(slideIsActive: true, activeSourceID: source, lockEpoch: other, isPlayerClosed: true), "andere Sperr-Epoche")
        #expect(!capture.permits(slideIsActive: true, activeSourceID: source, lockEpoch: .off, isPlayerClosed: false), "Player offen")
    }
}
