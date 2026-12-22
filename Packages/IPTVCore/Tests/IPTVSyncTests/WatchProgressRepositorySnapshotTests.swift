import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// TDD-Tests für den Titel-/Artwork-/Extension-Snapshot am `WatchProgressRepository` (B-213)
/// — ausgelagert aus `WatchProgressRepositoryTests` (eigene
/// Suite statt eines wachsenden Monolithen, reine Datei-Organisation, kein Verhaltensunterschied).
/// Deckt die MERGE-Semantik ab: `record(...)` darf einen bereits gespeicherten Snapshot einer
/// BESTEHENDEN Zeile nicht mit `nil`-Parametern löschen.
@Suite struct WatchProgressRepositorySnapshotTests {
    @Test func recordPersistsEpisodeTitleSnapshot() async throws {
        // B-213: `displayTitle`/`episodeSeriesTitle`/`containerExtension` sind der Titel-/
        // Artwork-/Extension-Snapshot fürs Weiterschauen-Rail bei Episoden-Fortschritt (kein
        // Cache-Join möglich) — müssen den Upsert-Zyklus überleben.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(
            streamID: "70001", sourceID: sourceID, kind: .series, position: 300, duration: 1200,
            displayTitle: "Northern Lights — Ankunft", episodeSeriesTitle: "Northern Lights",
            containerExtension: "mkv"
        )

        let stored = try await repo.progress(streamID: "70001", sourceID: sourceID, kind: .series)
        #expect(stored?.displayTitle == "Northern Lights — Ankunft")
        #expect(stored?.episodeSeriesTitle == "Northern Lights")
        #expect(stored?.containerExtension == "mkv")
    }

    @Test func recordWithoutTitleSnapshotLeavesFieldsNil() async throws {
        // Kanal-/Film-Fortschritt (Default-Weg): Felder bleiben nil, der Home-Join gegen
        // `CachedChannel` liefert dort weiterhin Titel/Artwork.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 60, duration: 3600)

        let stored = try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(stored?.displayTitle == nil)
        #expect(stored?.episodeSeriesTitle == nil)
        #expect(stored?.containerExtension == nil)
    }

    @Test func recordWithNilSnapshotDoesNotEraseExistingSnapshot() async throws {
        // Der Direct-Resume-Tap im Weiterschauen-Rail baut sein
        // `PlayableItem` OHNE `seriesTitle`/`containerExtension` neu (die stecken nur in der
        // ursprünglichen Episode-Instanz aus `SeriesDetailScreen`, nicht in der DB-Zeile) — der
        // erste Fortschritts-Schreibvorgang der resumten Session liefert deshalb `nil` für alle
        // drei Snapshot-Parameter. MERGE-Semantik: das darf den bereits gespeicherten Snapshot
        // NICHT löschen, sonst verblasst die Karte nach genau einem Resume.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(
            streamID: "70001", sourceID: sourceID, kind: .series, position: 300, duration: 1200,
            displayTitle: "Northern Lights — Ankunft", episodeSeriesTitle: "Northern Lights",
            containerExtension: "mkv"
        )
        // Resumte Session schreibt weiter, aber OHNE Snapshot-Parameter (Resume-Rekonstruktion).
        try await repo.record(
            streamID: "70001", sourceID: sourceID, kind: .series, position: 400, duration: 1200
        )

        let stored = try await repo.progress(streamID: "70001", sourceID: sourceID, kind: .series)
        #expect(stored?.positionSeconds == 400)
        #expect(stored?.displayTitle == "Northern Lights — Ankunft")
        #expect(stored?.episodeSeriesTitle == "Northern Lights")
        #expect(stored?.containerExtension == "mkv")
    }

    @Test func recordWithNewSnapshotOverwritesOldSnapshot() async throws {
        // Merge-Semantik heißt NICHT "erster Wert gewinnt für immer" — ein tatsächlich
        // mitgelieferter (nicht-nil) Wert überschreibt weiterhin ganz normal.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(
            streamID: "70001", sourceID: sourceID, kind: .series, position: 100, duration: 1200,
            displayTitle: "Alter Titel", episodeSeriesTitle: "Alte Serie",
            containerExtension: "mp4"
        )
        try await repo.record(
            streamID: "70001", sourceID: sourceID, kind: .series, position: 200, duration: 1200,
            displayTitle: "Neuer Titel", episodeSeriesTitle: "Neue Serie",
            containerExtension: "mkv"
        )

        let stored = try await repo.progress(streamID: "70001", sourceID: sourceID, kind: .series)
        #expect(stored?.displayTitle == "Neuer Titel")
        #expect(stored?.episodeSeriesTitle == "Neue Serie")
        #expect(stored?.containerExtension == "mkv")
    }
}

@Suite struct PlaybackStartDecisionTests {
    @Test func partialProgressOffersResumeOrRestartChoice() {
        let snapshot = makeSnapshot(position: 420, duration: 1_200)

        #expect(PlaybackStartDecision.requiresChoice(for: snapshot))
        #expect(PlaybackStartDecision.resumePosition(for: snapshot) == 420)
    }

    @Test(arguments: [0, 10])
    func insignificantProgressStartsDirectly(position: Double) {
        let snapshot = makeSnapshot(position: position, duration: 1_200)

        #expect(!PlaybackStartDecision.requiresChoice(for: snapshot))
        #expect(PlaybackStartDecision.resumePosition(for: snapshot) == nil)
    }

    @Test func practicallyFinishedProgressStartsDirectly() {
        let snapshot = makeSnapshot(position: 1_140, duration: 1_200)

        #expect(!PlaybackStartDecision.requiresChoice(for: snapshot))
        #expect(PlaybackStartDecision.resumePosition(for: snapshot) == nil)
    }

    @Test func unknownDurationStillOffersChoiceForMeaningfulPosition() {
        let snapshot = makeSnapshot(position: 420, duration: 0)

        #expect(PlaybackStartDecision.requiresChoice(for: snapshot))
        #expect(PlaybackStartDecision.resumePosition(for: snapshot) == 420)
    }

    @Test func restartPreservesOldProgressUntilPlaybackActuallyBegins() {
        #expect(!PlaybackStartDecision.shouldPersistProgress(
            resumePolicy: .fromStart, didBeginPlayback: false
        ))
        #expect(PlaybackStartDecision.shouldPersistProgress(
            resumePolicy: .fromStart, didBeginPlayback: true
        ))
        #expect(PlaybackStartDecision.shouldPersistProgress(
            resumePolicy: .automatic, didBeginPlayback: false
        ))
    }

    private func makeSnapshot(position: Double, duration: Double) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: "movie", sourceID: UUID(), kind: .vod,
            positionSeconds: position, durationSeconds: duration,
            updatedAt: Date(timeIntervalSince1970: 100), finished: false,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }
}
