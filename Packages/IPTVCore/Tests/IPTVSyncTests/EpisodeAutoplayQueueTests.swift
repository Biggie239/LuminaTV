import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-604 — die Politik der Autoplay-Warteschlange: nächster Listeneintrag derselben Staffel,
/// Staffelgrenze hält an (Produktentscheid), Lücken springen sichtbar zur nächsten vorhandenen
/// Folge (Produktentscheid).
@Suite struct EpisodeAutoplayQueueTests {
    /// Baut den Snapshot direkt über die Felder: Der Kern liest ihn nur, die Ableitung aus
    /// `OfflineDownload` gehört dem Download-Subsystem (B-771).
    private func completedDownload(
        streamID: String, sourceID: UUID
    ) -> DownloadSnapshot {
        DownloadSnapshot(
            id: UUID(),
            streamID: streamID,
            sourceID: sourceID,
            kind: .series,
            displayTitle: "Lokale Folge",
            episodeSeriesTitle: nil,
            containerExtension: nil,
            normalizedStreamKey: nil,
            currentAttemptID: UUID(),
            retainedAttemptIDs: [],
            relativeFilePath: nil,
            byteCount: 0,
            expectedByteCount: nil,
            allowsCellular: false,
            cellularStalled: false,
            cellularSynthesized: false,
            status: .completed,
            failureReason: nil,
            createdAt: Date(),
            providerArtworkURL: nil
        )
    }

    private func entry(
        id: String, season: Int?, episode: Int?, label: String? = nil
    ) -> EpisodeAutoplayQueue.Entry {
        EpisodeAutoplayQueue.Entry(
            item: PlayableItem(streamID: id, title: "Folge \(id)", kind: .series),
            seasonNumber: season, episodeNumber: episode,
            displayLabel: label ?? "S\(season.map(String.init) ?? "?") E\(episode.map(String.init) ?? "?")"
        )
    }

    @Test func theNextEpisodeOfTheSameSeasonIsReturned() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "1", season: 1, episode: 1),
            entry(id: "2", season: 1, episode: 2)
        ])
        #expect(queue.next(after: "1")?.item.streamID == "2")
    }

    @Test func theNextEpisodePrefersItsCompletedLocalDownload() {
        let sourceID = UUID()
        let onlineNext = PlayableItem(
            streamID: "2", title: "Online", kind: .series, sourceID: sourceID
        )
        let localNext = completedDownload(streamID: "2", sourceID: sourceID)
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: PlayableItem(
                    streamID: "1", title: "Folge 1", kind: .series, sourceID: sourceID
                ),
                seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01"
            ),
            EpisodeAutoplayQueue.Entry(
                onlineItem: onlineNext, preferredDownload: localNext,
                seasonNumber: 1, episodeNumber: 2, displayLabel: "S01 E02"
            )
        ])

        #expect(queue.next(after: "1")?.item.localDownloadID == localNext.id)
    }

    /// Produktentscheid „Lücken": Nach Folge 6 kommt die nächste VORHANDENE Folge (8) — die Queue
    /// liefert schlicht den nächsten Listeneintrag, der Sprung wird über die Beschriftung sichtbar.
    @Test func aGapJumpsToTheNextExistingEpisode() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "6", season: 1, episode: 6),
            entry(id: "8", season: 1, episode: 8)
        ])
        let next = queue.next(after: "6")
        #expect(next?.item.streamID == "8")
        #expect(next?.episodeNumber == 8)
    }

    /// Produktentscheid „Staffelende": KEINE automatische nächste Staffel — bewusste Pause an der
    /// natürlichen Grenze.
    @Test func aSeasonBoundaryStopsAutoplay() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "s1e10", season: 1, episode: 10),
            entry(id: "s2e1", season: 2, episode: 1)
        ])
        #expect(queue.next(after: "s1e10") == nil)
    }

    @Test func theLastEpisodeHasNoSuccessor() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "1", season: 1, episode: 1)
        ])
        #expect(queue.next(after: "1") == nil)
    }

    @Test func anUnknownStreamIDHasNoSuccessor() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "1", season: 1, episode: 1),
            entry(id: "2", season: 1, episode: 2)
        ])
        #expect(queue.next(after: "fremd") == nil)
    }

    /// Flache Listen ohne Staffel-Metadaten (bei M3U normal) bilden EINE durchgehende Staffel —
    /// Autoplay läuft dort weiter, statt an jeder Folge zu verhungern.
    @Test func aFlatListWithoutSeasonNumbersAdvances() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "1", season: nil, episode: nil),
            entry(id: "2", season: nil, episode: nil)
        ])
        #expect(queue.next(after: "1")?.item.streamID == "2")
    }

    /// Der Übergang von bekannter zu unbekannter Staffel ist eine Grenze — kein Raten.
    @Test func aTransitionFromKnownToUnknownSeasonStops() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "1", season: 1, episode: 10),
            entry(id: "2", season: nil, episode: nil)
        ])
        #expect(queue.next(after: "1") == nil)
    }

    /// Bei doppelt vorkommender Stream-ID zählt der ERSTE Treffer — deterministisch statt
    /// reihenfolgeabhängig.
    @Test func aDuplicateStreamIDResolvesToItsFirstOccurrence() {
        let queue = EpisodeAutoplayQueue(entries: [
            entry(id: "dup", season: 1, episode: 1),
            entry(id: "2", season: 1, episode: 2),
            entry(id: "dup", season: 2, episode: 1)
        ])
        #expect(queue.next(after: "dup")?.item.streamID == "2")
    }

    @Test func aLocalOnlySessionStopsBeforeAnOnlineSuccessor() {
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: PlayableItem(
                    streamID: "1", title: "Lokal", kind: .series,
                    localDownloadID: UUID()
                ),
                seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01"
            ),
            entry(id: "2", season: 1, episode: 2)
        ])

        #expect(queue.next(after: "1", requiresLocalPlayback: true) == nil)
    }

    @Test func aLocalOnlySessionCanAdvanceToADownloadedSuccessor() {
        let nextDownloadID = UUID()
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: PlayableItem(
                    streamID: "1", title: "Lokal", kind: .series,
                    localDownloadID: UUID()
                ),
                seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01"
            ),
            EpisodeAutoplayQueue.Entry(
                item: PlayableItem(
                    streamID: "2", title: "Auch lokal", kind: .series,
                    localDownloadID: nextDownloadID
                ),
                seasonNumber: 1, episodeNumber: 2, displayLabel: "S01 E02"
            )
        ])

        let next = queue.next(after: "1", requiresLocalPlayback: true)
        #expect(next?.item.localDownloadID == nextDownloadID)
    }
}
