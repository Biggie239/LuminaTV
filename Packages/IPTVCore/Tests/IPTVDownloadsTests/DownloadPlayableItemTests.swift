import Foundation
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Wert-Eingang der Offline-Wiedergabe (B-624-Neuentwurf, PR 4).
///
/// Die tragende Zusage ist die **Identität**: Ein offline geschauter Film und derselbe Film
/// online müssen denselben Fortschrittseintrag treffen. Wer die Hälfte im Zug ohne Netz sieht
/// und zu Hause weiterschaut, soll dort weitermachen, wo er aufgehört hat — und nicht zwei
/// halbe Fortschritte in „Weiterschauen" vorfinden.
@Suite struct DownloadPlayableItemTests {

    private func selectionSnapshot(
        streamID: String = "movie-1",
        sourceID: UUID? = UUID(),
        kind: ChannelKind = .vod,
        status: DownloadStatus = .completed
    ) -> DownloadSnapshot {
        let download = OfflineDownload(
            streamID: streamID, sourceID: sourceID ?? UUID(), kind: kind, displayTitle: "Lokal"
        )
        download.sourceID = sourceID
        let attempt = DownloadAttempt(
            downloadID: download.id,
            status: DownloadAttemptStatus(rawValue: status.rawValue) ?? .failed
        )
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }

    private func snapshot(
        streamID: String = "movie-1",
        sourceID: UUID = UUID(),
        kind: ChannelKind = .vod,
        seriesTitle: String? = nil
    ) async throws -> DownloadSnapshot {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        return try await registry.enqueue(
            streamID: streamID, sourceID: sourceID, kind: kind, displayTitle: "Der Film",
            episodeSeriesTitle: seriesTitle, containerExtension: "mkv",
            normalizedStreamKey: "key-1", allowsCellular: false
        )
    }

    @Test func theItemKeepsTheContentIdentityOfTheOnlineWay() async throws {
        let sourceID = UUID()
        let row = try await snapshot(streamID: "movie-42", sourceID: sourceID)
        let item = PlayableItem(download: row)

        // Genau diese drei bilden die Identität (`PlayableItem.id`) — und damit den
        // gemeinsamen Fortschritt.
        #expect(item.streamID == "movie-42")
        #expect(item.sourceID == sourceID)
        #expect(item.kind == .vod)

        let online = PlayableItem(streamID: "movie-42", title: "Der Film", kind: .vod, sourceID: sourceID)
        #expect(item.id == online.id)
    }

    @Test func theItemCarriesTheDownloadIdentifierAndNoAddress() async throws {
        let row = try await snapshot()
        let item = PlayableItem(download: row)

        #expect(item.localDownloadID == row.id)
        // **Keine Adresse im Item** (ADR 0002): Die Zeile speichert keine, und die lokale Datei
        // kommt zur Ladezeit über den Lease — nie aus dem Wert, den eine View in der Hand hält.
        #expect(item.streamURL == nil)
    }

    @Test func anEpisodeKeepsItsSeriesTitle() async throws {
        let row = try await snapshot(kind: .series, seriesTitle: "Die Serie")
        let item = PlayableItem(download: row)

        #expect(item.kind == .series)
        // Der reine Serientitel wird für den Weiterschauen-Eintrag gebraucht; für Episoden gibt
        // es keinen Cache-Join, aus dem er sich nachträglich holen ließe.
        #expect(item.seriesTitle == "Die Serie")
    }

    @Test func everyOnlineItemStaysWithoutADownloadIdentifier() {
        // Der Default darf keinen bestehenden Aufrufer verändern — sonst würde ein Online-Item
        // versehentlich den Lease-Weg nehmen.
        let manual = PlayableItem(streamID: "s", title: "t", kind: .vod)
        #expect(manual.localDownloadID == nil)

        let episode = PlayableItem(
            episode: XtreamEpisode(
                id: 70009, episodeNum: 1, title: "Folge", containerExtension: "mp4", season: 1
            ),
            seriesTitle: "Serie", sourceID: UUID(), parentSeriesStreamID: nil
        )
        #expect(episode?.localDownloadID == nil)
    }

    @Test func aCompletedDownloadWithTheSameContentIdentityIsPreferredForPlayback() {
        let sourceID = UUID()
        let online = PlayableItem(
            streamID: "episode-7", title: "Online", kind: .series, sourceID: sourceID
        )
        let local = selectionSnapshot(streamID: "episode-7", sourceID: sourceID, kind: .series)

        let selected = PlayableItem.preferredPlaybackItem(onlineItem: online, download: local)

        #expect(selected.localDownloadID == local.id)
    }

    @Test func theDownloadItemInheritsTheNumberingAndDurationFromTheOnlineItem() {
        let sourceID = UUID()
        let numbering = EpisodeNumbering(season: 2, episode: 7)
        let online = PlayableItem(
            streamID: "episode-7", title: "Online", kind: .series, sourceID: sourceID,
            expectedDurationSeconds: 2_700, episodeNumbering: numbering
        )
        let local = selectionSnapshot(streamID: "episode-7", sourceID: sourceID, kind: .series)

        let selected = PlayableItem.preferredPlaybackItem(onlineItem: online, download: local)
        #expect(selected.localDownloadID == local.id)
        #expect(selected.episodeNumbering == numbering)
        #expect(selected.expectedDurationSeconds == 2_700)

        let queued = EpisodeAutoplayQueue.Entry(
            onlineItem: online, preferredDownload: local, seasonNumber: 2, episodeNumber: 7, displayLabel: "S02 E07"
        )
        #expect(queued.item.localDownloadID == local.id)
        #expect(queued.item.episodeNumbering == numbering)
        #expect(queued.item.expectedDurationSeconds == 2_700)
    }

    @Test func onlyACompletedDownloadWithTheExactContentIdentityReplacesTheOnlineItem() {
        let sourceID = UUID()
        let online = PlayableItem(
            streamID: "episode-7", title: "Online", kind: .series, sourceID: sourceID
        )
        let candidates = [
            selectionSnapshot(streamID: "episode-7", sourceID: sourceID, kind: .series, status: .queued),
            selectionSnapshot(streamID: "other", sourceID: sourceID, kind: .series),
            selectionSnapshot(streamID: "episode-7", sourceID: UUID(), kind: .series),
            selectionSnapshot(streamID: "episode-7", sourceID: sourceID, kind: .vod),
            selectionSnapshot(streamID: "episode-7", sourceID: nil, kind: .series)
        ]

        for candidate in candidates {
            #expect(PlayableItem.preferredPlaybackItem(onlineItem: online, download: candidate) == online)
        }
        #expect(PlayableItem.preferredPlaybackItem(onlineItem: online, download: nil) == online)
    }
}
