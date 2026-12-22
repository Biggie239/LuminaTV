import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct SeriesSeasonDownloadPlanTests {

    private struct Definition {
        let streamID: String
        let status: DownloadStatus
        let failureReason: DownloadFailureReason?
    }

    private let sourceID = UUID()

    @Test("Der Staffelplan dedupliziert sichtbare Streams stabil und klassifiziert jede Zeile")
    func stableVisibleOrderAndCompleteClassification() {
        let definitions = [
            Definition(streamID: "completed", status: .completed, failureReason: nil),
            Definition(streamID: "failed-retry", status: .failed, failureReason: .networkUnavailable),
            Definition(streamID: "failed-permanent", status: .failed, failureReason: .unsupportedFormat),
            Definition(streamID: "cancelled", status: .cancelled, failureReason: nil),
            Definition(streamID: "interrupted", status: .interrupted, failureReason: .transferInterrupted),
            Definition(streamID: "queued", status: .queued, failureReason: nil),
            Definition(streamID: "preparing", status: .preparing, failureReason: nil),
            Definition(streamID: "downloading", status: .downloading, failureReason: nil),
            Definition(streamID: "finishing", status: .finishing, failureReason: nil),
            Definition(streamID: "preempting", status: .preempting, failureReason: nil),
            Definition(streamID: "cancelling", status: .cancelling, failureReason: nil),
            Definition(streamID: "removing", status: .removing, failureReason: nil),
            Definition(streamID: "failed-nil-reason", status: .failed, failureReason: nil),
            Definition(streamID: "new", status: .queued, failureReason: nil)
        ]
        let episodes = definitions.map { episode($0.streamID) }
        let downloads = definitions.dropLast().map { definition in
            snapshot(
                id: UUID(),
                streamID: definition.streamID,
                status: definition.status,
                failureReason: definition.failureReason
            )
        }

        let plan = SeriesSeasonDownloadPlan(
            visibleEpisodes: episodes,
            downloads: downloads,
            sourceID: sourceID
        )

        #expect(plan.total == definitions.count)
        #expect(plan.offline == 1)
        #expect(plan.newStreamIDs == ["new"])
        #expect(plan.retryableIDs == [
            downloads[1].id, downloads[3].id, downloads[4].id, downloads[12].id
        ])
        #expect(plan.stoppableIDs == [
            downloads[5].id, downloads[6].id, downloads[7].id,
            downloads[8].id, downloads[9].id
        ])
        #expect(plan.removableIdleIDs == [
            downloads[0].id, downloads[1].id, downloads[2].id,
            downloads[3].id, downloads[4].id, downloads[12].id
        ])
        #expect(plan.activeCount == 7)
        #expect(plan.permanentlyUnavailableCount == 1)
    }

    @Test("Deduplizierung nutzt nur exakte streamIDs und ignoriert fremde Scopes")
    func exactStreamIdentityOnly() {
        let duplicateFirst = episode("same-stream")
        let duplicateSecond = SeriesEpisodeProgressResolver.Episode(
            id: "different-row", streamID: "same-stream", seasonLabel: "Staffel 1",
            seasonNumber: 1, episodeLabel: "Folge 2", episodeNumber: 2
        )
        let separateStream = episode("same-normalized-key")
        let visible = [duplicateFirst, duplicateSecond, separateStream]

        let exactCompleted = snapshot(
            streamID: "same-stream", status: .completed, normalizedStreamKey: "shared-key"
        )
        let differentExactStream = snapshot(
            streamID: "same-normalized-key", status: .failed,
            failureReason: .unsupportedFormat, normalizedStreamKey: "shared-key"
        )
        let foreignSource = snapshot(
            streamID: "foreign-source", status: .completed, sourceID: UUID()
        )
        let foreignKind = snapshot(
            streamID: "foreign-kind", status: .completed, kind: .vod
        )

        let plan = SeriesSeasonDownloadPlan(
            visibleEpisodes: visible + [episode("foreign-source"), episode("foreign-kind")],
            downloads: [exactCompleted, differentExactStream, foreignSource, foreignKind],
            sourceID: sourceID
        )

        #expect(plan.total == 4)
        #expect(plan.offline == 1)
        #expect(plan.newStreamIDs == ["foreign-source", "foreign-kind"])
        #expect(plan.permanentlyUnavailableCount == 1)
        #expect(plan.removableIdleIDs == [exactCompleted.id, differentExactStream.id])
    }

    @Test("Ein fehlender Fehlergrund bleibt retrybar, sourceUnavailable dagegen permanent")
    func failureReasonClassification() {
        let nilReason = snapshot(streamID: "nil-reason", status: .failed)
        let sourceUnavailable = snapshot(
            streamID: "source-unavailable", status: .failed,
            failureReason: .sourceUnavailable
        )
        let normalFailure = snapshot(
            streamID: "normal-failure", status: .failed,
            failureReason: .transferFailed
        )

        let plan = SeriesSeasonDownloadPlan(
            visibleEpisodes: [
                episode("nil-reason"), episode("source-unavailable"), episode("normal-failure")
            ],
            downloads: [nilReason, sourceUnavailable, normalFailure],
            sourceID: sourceID
        )

        #expect(plan.retryableIDs == [nilReason.id, normalFailure.id])
        #expect(plan.permanentlyUnavailableCount == 1)
        #expect(plan.removableIdleIDs == [nilReason.id, sourceUnavailable.id, normalFailure.id])
    }

    @Test("Ohne startbare Quelle bleibt die reine Klassifikation vollständig")
    func unavailableSourcePreservesClassification() {
        let retryable = snapshot(
            streamID: "retryable", status: .failed, failureReason: .networkUnavailable
        )

        let plan = SeriesSeasonDownloadPlan(
            visibleEpisodes: [episode("new"), episode("retryable")],
            downloads: [retryable],
            sourceID: sourceID,
            canStartNewAttempt: false
        )

        #expect(plan.total == 2)
        #expect(plan.newStreamIDs == ["new"])
        #expect(plan.retryableIDs == [retryable.id])
        #expect(plan.removableIdleIDs == [retryable.id])
        #expect(!plan.canStartNewAttempt)
    }

    private func episode(_ streamID: String) -> SeriesEpisodeProgressResolver.Episode {
        .init(
            streamID: streamID, seasonLabel: "Staffel 1", seasonNumber: 1,
            episodeLabel: streamID, episodeNumber: nil
        )
    }

    private func snapshot(
        id: UUID = UUID(),
        streamID: String,
        status: DownloadStatus,
        failureReason: DownloadFailureReason? = nil,
        sourceID: UUID? = nil,
        kind: ChannelKind = .series,
        normalizedStreamKey: String? = nil
    ) -> DownloadSnapshot {
        let download = OfflineDownload(
            streamID: streamID,
            sourceID: sourceID ?? self.sourceID,
            kind: kind,
            displayTitle: streamID,
            normalizedStreamKey: normalizedStreamKey
        )
        download.id = id
        let attempt = DownloadAttempt(
            downloadID: id,
            status: DownloadAttemptStatus(rawValue: status.rawValue) ?? .failed,
            failureReason: failureReason
        )
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }
}
