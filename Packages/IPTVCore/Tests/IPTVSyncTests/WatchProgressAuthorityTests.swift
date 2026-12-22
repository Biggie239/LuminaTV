import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct WatchProgressAuthorityTests {
    @Test(arguments: [false, true])
    func allReadsUseSameAuthorityRuleRegardlessOfInsertOrder(reverseOrder: Bool) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await insertConflictingRows(
            into: repository, sourceID: sourceID, reverseOrder: reverseOrder
        )

        let finishedProgress = try await repository.progress(
            streamID: "finished", sourceID: sourceID, kind: .series
        )
        let hiddenProgress = try await repository.progress(
            streamID: "hidden", sourceID: sourceID, kind: .series
        )
        let batch = try await repository.progressSnapshots(
            streamIDs: ["finished", "hidden", "control"], sourceID: sourceID, kind: .series
        )
        let recent = try await repository.recent(limit: 10, visibleSourceIDs: [sourceID])

        #expect(finishedProgress == nil)
        #expect(hiddenProgress?.displayTitle == "Alpha hidden")
        #expect(batch["finished"]?.finished == true)
        #expect(batch["hidden"]?.displayTitle == "Alpha hidden")
        #expect(recent.map(\.streamID) == ["control"])
    }

    @Test(arguments: [false, true])
    func hidingEqualTimestampDuplicatesPreservesAuthoritativePosition(reverseOrder: Bool) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let timestamp = Date(timeIntervalSince1970: 100)
        let positions: [Double] = reverseOrder ? [300, 60] : [60, 300]
        for position in positions {
            let progress = WatchProgress(
                streamID: "episode", sourceID: sourceID, kind: .series,
                positionSeconds: position, durationSeconds: 1_000
            )
            progress.updatedAt = timestamp
            try await repository.insertForTest(progress)
        }

        try await repository.setHiddenFromContinueWatching(
            streamID: "episode", sourceID: sourceID, kind: .series
        )

        let progress = try await repository.progress(
            streamID: "episode", sourceID: sourceID, kind: .series
        )
        let batch = try await repository.progressSnapshots(
            streamIDs: ["episode"], sourceID: sourceID, kind: .series
        )
        let recent = try await repository.recent(limit: 10, visibleSourceIDs: [sourceID])
        #expect(progress?.positionSeconds == 300)
        #expect(batch["episode"]?.positionSeconds == 300)
        #expect(recent.isEmpty)
    }

    private func insertConflictingRows(
        into repository: WatchProgressRepository,
        sourceID: UUID,
        reverseOrder: Bool
    ) async throws {
        let timestamp = Date(timeIntervalSince1970: 100)
        let rows = [
            ProgressSpec("finished", 900, false, "Visible unfinished", false),
            ProgressSpec("finished", 100, true, "Finished", false),
            ProgressSpec("hidden", 100, false, "Zulu visible", false),
            ProgressSpec("hidden", 100, false, "Alpha hidden", true),
            ProgressSpec("control", 300, false, "Control", false)
        ]
        for row in reverseOrder ? rows.reversed() : rows {
            let progress = WatchProgress(
                streamID: row.streamID, sourceID: sourceID, kind: .series,
                positionSeconds: row.position, durationSeconds: 1_000,
                finished: row.finished, displayTitle: row.displayTitle
            )
            progress.updatedAt = timestamp
            progress.hiddenFromContinueWatching = row.hidden
            try await repository.insertForTest(progress)
        }
    }

    private struct ProgressSpec: Sendable {
        let streamID: String
        let position: Double
        let finished: Bool
        let displayTitle: String
        let hidden: Bool

        init(_ streamID: String, _ position: Double, _ finished: Bool, _ displayTitle: String, _ hidden: Bool) {
            self.streamID = streamID
            self.position = position
            self.finished = finished
            self.displayTitle = displayTitle
            self.hidden = hidden
        }
    }
}
