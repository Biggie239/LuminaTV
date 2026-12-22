import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-908 P5a (Plan §29.2, K5, Korrektur A11): Ein reiner Download-Start trägt keine Titel-Kennung; erst die Wahl der
/// fertigen Datei über `preferredPlaybackItem` übernimmt sie vom Online-Item. Alle Titel sind erfunden.
@Suite struct PlayableItemDownloadTitleKeyTests {
    private func completed(streamID: String, sourceID: UUID, kind: ChannelKind) -> DownloadSnapshot {
        let download = OfflineDownload(streamID: streamID, sourceID: sourceID, kind: kind, displayTitle: "Lokal")
        let attempt = DownloadAttempt(downloadID: download.id, status: .completed)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }

    @Test func einReinerDownloadStartTraegtKeineKennung() {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let row = completed(streamID: "film-1", sourceID: UUID(), kind: .vod)
            #expect(PlayableItem(download: row).titleKey == nil)
        }
    }

    @Test func dieWahlDerDateiUebernimmtDieKennungVomOnlineItem() {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let sourceID = UUID()
            let online = PlayableItem(streamID: "film-1", title: "Testfilm", kind: .vod, sourceID: sourceID, titleKey: "t:603")
            let selected = PlayableItem.preferredPlaybackItem(
                onlineItem: online, download: completed(streamID: "film-1", sourceID: sourceID, kind: .vod)
            )
            #expect(selected.localDownloadID != nil)
            #expect(selected.titleKey == "t:603")
            let offlineOnly = PlayableItem.preferredPlaybackItem(
                onlineItem: PlayableItem(streamID: "film-1", title: "Testfilm", kind: .vod, sourceID: sourceID),
                download: completed(streamID: "film-1", sourceID: sourceID, kind: .vod)
            )
            #expect(offlineOnly.titleKey == nil, "ohne Behauptung am Online-Item keine am Download-Item")
        }
    }
}
