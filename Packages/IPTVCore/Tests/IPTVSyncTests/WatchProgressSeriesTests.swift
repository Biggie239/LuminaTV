import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct WatchProgressSeriesTests {
    @Test func seriesCompletionPersistsFinishedSnapshot() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repository.record(
            streamID: "episode-1", sourceID: sourceID, kind: .series,
            position: 1_140, duration: 1_200,
            displayTitle: "Nordlicht — Ankunft", episodeSeriesTitle: "Nordlicht",
            containerExtension: "mkv"
        )

        let snapshots = try await repository.progressSnapshots(
            streamIDs: ["episode-1"], sourceID: sourceID, kind: .series
        )
        let stored = snapshots["episode-1"]
        #expect(stored?.finished == true)
        #expect(stored?.positionSeconds == 1_140)
        #expect(stored?.durationSeconds == 1_200)
        #expect(stored?.displayTitle == "Nordlicht — Ankunft")
        #expect(stored?.episodeSeriesTitle == "Nordlicht")
        #expect(stored?.containerExtension == "mkv")
        #expect(try await repository.matchCount(
            streamID: "episode-1", sourceID: sourceID, kind: .series
        ) == 1)
        #expect(try await repository.progress(
            streamID: "episode-1", sourceID: sourceID, kind: .series
        ) == nil)
        #expect(try await repository.recent(limit: 10, visibleSourceIDs: [sourceID]).isEmpty)
    }

    @Test func vodCompletionStillDeletesProgress() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repository.record(
            streamID: "movie-1", sourceID: sourceID, kind: .vod,
            position: 1_140, duration: 1_200
        )

        #expect(try await repository.matchCount(
            streamID: "movie-1", sourceID: sourceID, kind: .vod
        ) == 0)
        #expect(try await repository.progressSnapshots(
            streamIDs: ["movie-1"], sourceID: sourceID, kind: .vod
        ).isEmpty)
    }

    @Test func replayClearsFinishedSeriesMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repository.record(
            streamID: "episode-1", sourceID: sourceID, kind: .series,
            position: 1_140, duration: 1_200
        )
        try await repository.record(
            streamID: "episode-1", sourceID: sourceID, kind: .series,
            position: 120, duration: 1_200
        )

        let snapshots = try await repository.progressSnapshots(
            streamIDs: ["episode-1"], sourceID: sourceID, kind: .series
        )
        #expect(snapshots["episode-1"]?.finished == false)
        #expect(snapshots["episode-1"]?.positionSeconds == 120)
        #expect(try await repository.progress(
            streamID: "episode-1", sourceID: sourceID, kind: .series
        )?.positionSeconds == 120)
    }

    @Test func batchReturnsNewestDuplicateIncludingFinishedState() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repository.insertForTest(makeProgress(
            streamID: "episode-1", sourceID: sourceID, position: 300,
            finished: false, updatedAt: Date(timeIntervalSince1970: 100)
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "episode-1", sourceID: sourceID, position: 1_200,
            finished: true, updatedAt: Date(timeIntervalSince1970: 200)
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "episode-2", sourceID: sourceID, position: 60,
            finished: false, updatedAt: Date(timeIntervalSince1970: 150)
        ))

        let snapshots = try await repository.progressSnapshots(
            streamIDs: ["episode-1", "episode-2"], sourceID: sourceID, kind: .series
        )

        #expect(snapshots.count == 2)
        #expect(snapshots["episode-1"]?.positionSeconds == 1_200)
        #expect(snapshots["episode-1"]?.finished == true)
        #expect(snapshots["episode-2"]?.positionSeconds == 60)
        #expect(snapshots["episode-2"]?.finished == false)
    }

    @Test func emptyBatchReturnsEmptyResult() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)

        let snapshots = try await repository.progressSnapshots(
            streamIDs: [], sourceID: UUID(), kind: .series
        )

        #expect(snapshots.isEmpty)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -42])
    func recordNormalizesInvalidPositionToZero(position: Double) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repository.record(
            streamID: "episode-invalid-position", sourceID: sourceID, kind: .series,
            position: position, duration: 1_200
        )

        let snapshot = try await repository.progressSnapshots(
            streamIDs: ["episode-invalid-position"], sourceID: sourceID, kind: .series
        )["episode-invalid-position"]
        #expect(snapshot?.positionSeconds == 0)
        #expect(snapshot?.durationSeconds == 1_200)
        #expect(snapshot?.finished == false)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -1, 0])
    func recordTreatsInvalidDurationAsUnknown(duration: Double) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repository.record(
            streamID: "episode-invalid-duration", sourceID: sourceID, kind: .series,
            position: 100_000, duration: duration
        )

        let snapshot = try await repository.progressSnapshots(
            streamIDs: ["episode-invalid-duration"], sourceID: sourceID, kind: .series
        )["episode-invalid-duration"]
        #expect(snapshot?.positionSeconds == 100_000)
        #expect(snapshot?.durationSeconds == 0)
        #expect(snapshot?.finished == false)
    }

    @Test func batchUsesDeterministicConflictRulesForEqualTimestamps() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let timestamp = Date(timeIntervalSince1970: 100)

        try await repository.insertForTest(makeProgress(
            streamID: "finished", sourceID: sourceID, position: 900,
            duration: 1_000, finished: false, updatedAt: timestamp
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "finished", sourceID: sourceID, position: 100,
            duration: 1_000, finished: true, updatedAt: timestamp
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "position", sourceID: sourceID, position: .nan,
            duration: 1_000, finished: false, updatedAt: timestamp
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "position", sourceID: sourceID, position: 500,
            duration: 1_000, finished: false, updatedAt: timestamp
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "duration", sourceID: sourceID, position: 100,
            duration: 1_000, finished: false, updatedAt: timestamp
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "duration", sourceID: sourceID, position: 100,
            duration: 2_000, finished: false, updatedAt: timestamp
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "lexical", sourceID: sourceID, position: 100,
            duration: 1_000, finished: false, updatedAt: timestamp,
            displayTitle: "Alpha"
        ))
        try await repository.insertForTest(makeProgress(
            streamID: "lexical", sourceID: sourceID, position: 100,
            duration: 1_000, finished: false, updatedAt: timestamp,
            displayTitle: "Zulu"
        ))

        let snapshots = try await repository.progressSnapshots(
            streamIDs: ["finished", "position", "duration", "lexical"],
            sourceID: sourceID,
            kind: .series
        )

        #expect(snapshots["finished"]?.finished == true)
        #expect(snapshots["position"]?.positionSeconds == 500)
        #expect(snapshots["duration"]?.durationSeconds == 2_000)
        #expect(snapshots["lexical"]?.displayTitle == "Zulu")
    }

    private func makeProgress(
        streamID: String,
        sourceID: UUID,
        position: Double,
        duration: Double = 1_200,
        finished: Bool,
        updatedAt: Date,
        displayTitle: String? = nil
    ) -> WatchProgress {
        let row = WatchProgress(
            streamID: streamID, sourceID: sourceID, kind: .series,
            positionSeconds: position, durationSeconds: duration, finished: finished,
            displayTitle: displayTitle
        )
        row.updatedAt = updatedAt
        return row
    }
}
