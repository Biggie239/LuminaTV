import Foundation
import IPTVModels
import IPTVSync

/// Reine Zustandsklassifikation einer sichtbaren Staffel für eine Download-Aktion.
///
/// Die Rechnung kennt weder Registry noch Dateisystem. Die sichtbare Reihenfolge ist die
/// Reihenfolge der Eingabe; doppelte Anbieterzeilen mit derselben exakten `streamID` werden
/// stabil zusammengeführt, wobei der erste Eintrag gewinnt.
public struct SeriesSeasonDownloadPlan: Sendable, Equatable {
    public let total: Int
    public let offline: Int
    public let newStreamIDs: [String]
    public let retryableIDs: [UUID]
    public let stoppableIDs: [UUID]
    public let removableIdleIDs: [UUID]
    public let activeCount: Int
    public let permanentlyUnavailableCount: Int
    public let canStartNewAttempt: Bool

    private enum StatusRole {
        case offline
        case retryableIdle
        case permanentlyUnavailable
        case stoppable
        case blockedActive
    }

    public init(
        visibleEpisodes: [SeriesEpisodeProgressResolver.Episode],
        downloads: [DownloadSnapshot],
        sourceID: UUID,
        canStartNewAttempt: Bool = true
    ) {
        let orderedStreamIDs = Self.uniqueStreamIDs(in: visibleEpisodes)
        let downloadsByStreamID = Self.scopedDownloads(downloads, sourceID: sourceID)

        total = orderedStreamIDs.count
        var offlineCount = 0
        var newIDs: [String] = []
        var retryable: [UUID] = []
        var stoppable: [UUID] = []
        var removableIdle: [UUID] = []
        var active = 0
        var permanent = 0

        for streamID in orderedStreamIDs {
            guard let download = downloadsByStreamID[streamID] else {
                newIDs.append(streamID)
                continue
            }

            switch Self.role(for: download.status, failureReason: download.failureReason) {
            case .offline:
                offlineCount += 1
                removableIdle.append(download.id)

            case .retryableIdle:
                retryable.append(download.id)
                removableIdle.append(download.id)

            case .permanentlyUnavailable:
                permanent += 1
                removableIdle.append(download.id)

            case .stoppable:
                active += 1
                stoppable.append(download.id)

            case .blockedActive:
                // Diese Zustände belegen den aktiven Lebenszyklus, sind aber bereits in einer
                // unaufhebbaren Abbruch-/Löschphase und dürfen nicht erneut angefasst werden.
                active += 1
            }
        }

        offline = offlineCount
        newStreamIDs = newIDs
        retryableIDs = retryable
        stoppableIDs = stoppable
        removableIdleIDs = removableIdle
        activeCount = active
        permanentlyUnavailableCount = permanent
        self.canStartNewAttempt = canStartNewAttempt
    }

    private static func uniqueStreamIDs(
        in episodes: [SeriesEpisodeProgressResolver.Episode]
    ) -> [String] {
        var seen = Set<String>()
        return episodes.compactMap { episode in
            seen.insert(episode.streamID).inserted ? episode.streamID : nil
        }
    }

    private static func scopedDownloads(
        _ downloads: [DownloadSnapshot], sourceID: UUID
    ) -> [String: DownloadSnapshot] {
        var result: [String: DownloadSnapshot] = [:]
        for download in downloads
            where download.sourceID == sourceID && download.kind == .series
            && result[download.streamID] == nil {
            result[download.streamID] = download
        }
        return result
    }

    private static func role(
        for status: DownloadStatus, failureReason: DownloadFailureReason?
    ) -> StatusRole {
        switch status {
        case .completed:
            .offline
        case .failed:
            switch failureReason {
            case .unsupportedFormat, .sourceUnavailable:
                .permanentlyUnavailable
            default:
                .retryableIdle
            }
        case .cancelled, .interrupted:
            .retryableIdle
        case .queued, .preparing, .downloading, .finishing, .preempting, .suspended:
            // `suspended` zählt als laufend (B-859): Ein Sammelstart darf die wegen eines fremd
            // belegten Zugangs wartende Zeile nicht stillschweigend freigeben.
            .stoppable
        case .cancelling, .removing:
            .blockedActive
        }
    }
}
