import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct SeriesEpisodeProgressResolverTests {
    @Test func newestPartialEpisodeBecomesResumeTarget() {
        let episodes = makeEpisodes()
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: episodes,
            snapshots: [
                "s1e1": makeSnapshot(
                    streamID: "s1e1", position: 300, duration: 1_200,
                    updatedAt: Date(timeIntervalSince1970: 100)
                ),
                "s2e1": makeSnapshot(
                    streamID: "s2e1", position: 900, duration: 1_500,
                    updatedAt: Date(timeIntervalSince1970: 200)
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episodes[2], action: .resume, remainingSeconds: 600
        ))
        #expect(result.cta?.action.playbackResumePolicy == .automatic)
        #expect(result.initialSeasonLabel == "Staffel 2")
        #expect(result.rows[2].progressFraction == 0.6)
    }

    @Test func firstUnwatchedEpisodeBecomesPlayTargetWithoutPartialProgress() {
        let episodes = makeEpisodes()
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: episodes,
            snapshots: [
                "s1e1": makeSnapshot(
                    streamID: "s1e1", position: 1_200, duration: 1_200,
                    updatedAt: Date(timeIntervalSince1970: 100), finished: true
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episodes[1], action: .play, remainingSeconds: nil
        ))
        #expect(result.initialSeasonLabel == "Staffel 1")
        #expect(result.rows[0].isFinished)
        #expect(result.rows[0].progressFraction == nil)
    }

    @Test func allFinishedEpisodesRestartAtFirstEpisode() {
        let episodes = makeEpisodes()
        let snapshots = Dictionary(uniqueKeysWithValues: episodes.enumerated().map { index, episode in
            (episode.streamID, makeSnapshot(
                streamID: episode.streamID, position: 1_200, duration: 1_200,
                updatedAt: Date(timeIntervalSince1970: Double(index)), finished: true
            ))
        })

        let result = SeriesEpisodeProgressResolver.resolve(episodes: episodes, snapshots: snapshots)

        #expect(result.cta == .init(
            episode: episodes[0], action: .restart, remainingSeconds: nil
        ))
        #expect(result.cta?.action.playbackResumePolicy == .fromStart)
        #expect(result.initialSeasonLabel == "Staffel 1")
        let allRowsAreFinished = result.rows.allSatisfy { $0.isFinished }
        #expect(allRowsAreFinished)
    }

    @Test func emptyEpisodesProduceNoTargetOrSeason() {
        let result = SeriesEpisodeProgressResolver.resolve(episodes: [], snapshots: [:])

        #expect(result.rows.isEmpty)
        #expect(result.cta == nil)
        #expect(result.initialSeasonLabel == nil)
    }

    @Test func duplicateStreamIDsKeepDistinctRowsWhileSharingProgress() {
        let first = SeriesEpisodeProgressResolver.Episode(
            id: "row-1", streamID: "shared-stream", seasonLabel: "Staffel 1",
            seasonNumber: 1, episodeLabel: "Folge 1", episodeNumber: 1
        )
        let second = SeriesEpisodeProgressResolver.Episode(
            id: "row-2", streamID: "shared-stream", seasonLabel: "Staffel 1",
            seasonNumber: 1, episodeLabel: "Folge 2", episodeNumber: 2
        )
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: [first, second],
            snapshots: [
                "shared-stream": makeSnapshot(
                    streamID: "shared-stream", position: 300, duration: 1_200,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            ]
        )

        #expect(result.rows.map(\.episode.id) == ["row-1", "row-2"])
        #expect(result.rows.map(\.progressFraction) == [0.25, 0.25])
        #expect(result.cta?.episode.id == "row-1")
        #expect(result.cta?.episode.streamID == "shared-stream")
    }

    @Test func episodeIDDefaultsToStreamID() {
        let episode = SeriesEpisodeProgressResolver.Episode(
            streamID: "stream-42", seasonLabel: "Folgen", seasonNumber: nil,
            episodeLabel: "Folge", episodeNumber: nil
        )

        #expect(episode.id == "stream-42")
    }

    @Test func unknownDurationStillOffersResumeWithoutProgressFraction() {
        let episode = SeriesEpisodeProgressResolver.Episode(
            streamID: "extra-1", seasonLabel: "Weitere Folgen", seasonNumber: nil,
            episodeLabel: "Bonus", episodeNumber: nil
        )
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: [episode],
            snapshots: [
                episode.streamID: makeSnapshot(
                    streamID: episode.streamID, position: 300, duration: 0,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episode, action: .resume, remainingSeconds: nil
        ))
        #expect(result.cta?.action.playbackResumePolicy == .automatic)
        #expect(result.rows[0].progressFraction == nil)
        #expect(!result.rows[0].isFinished)
    }

    @Test func insignificantEpisodeProgressDoesNotBecomeResumeTarget() {
        let episode = makeEpisodes()[0]
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: [episode],
            snapshots: [
                episode.streamID: makeSnapshot(
                    streamID: episode.streamID, position: 10, duration: 1_200,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episode, action: .play, remainingSeconds: nil
        ))
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -30])
    func invalidPositionIsTreatedAsNotStarted(position: Double) {
        let episode = makeEpisodes()[0]
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: [episode],
            snapshots: [
                episode.streamID: makeSnapshot(
                    streamID: episode.streamID, position: position, duration: 1_200,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episode, action: .play, remainingSeconds: nil
        ))
        #expect(result.rows[0].progressFraction == 0)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -1, 0])
    func invalidDurationOffersResumeWithoutProgressOrRemainingTime(duration: Double) {
        let episode = makeEpisodes()[0]
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: [episode],
            snapshots: [
                episode.streamID: makeSnapshot(
                    streamID: episode.streamID, position: 300, duration: duration,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episode, action: .resume, remainingSeconds: nil
        ))
        #expect(result.rows[0].progressFraction == nil)
    }

    @Test func positionBeyondDurationIsPracticallyFinishedAndDoesNotResume() {
        let episode = makeEpisodes()[0]
        let result = SeriesEpisodeProgressResolver.resolve(
            episodes: [episode],
            snapshots: [
                episode.streamID: makeSnapshot(
                    streamID: episode.streamID, position: 1_500, duration: 1_200,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            ]
        )

        #expect(result.cta == .init(
            episode: episode, action: .play, remainingSeconds: nil
        ))
        #expect(result.rows[0].progressFraction == 1)
    }

    private func makeEpisodes() -> [SeriesEpisodeProgressResolver.Episode] {
        [
            .init(
                streamID: "s1e1", seasonLabel: "Staffel 1", seasonNumber: 1,
                episodeLabel: "Folge 1", episodeNumber: 1
            ),
            .init(
                streamID: "s1e2", seasonLabel: "Staffel 1", seasonNumber: 1,
                episodeLabel: "Folge 2", episodeNumber: 2
            ),
            .init(
                streamID: "s2e1", seasonLabel: "Staffel 2", seasonNumber: 2,
                episodeLabel: "Folge 1", episodeNumber: 1
            )
        ]
    }

    private func makeSnapshot(
        streamID: String,
        position: Double,
        duration: Double,
        updatedAt: Date,
        finished: Bool = false
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: streamID, sourceID: UUID(), kind: .series,
            positionSeconds: position, durationSeconds: duration,
            updatedAt: updatedAt, finished: finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }
}
