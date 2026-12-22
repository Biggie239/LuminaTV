import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct SeriesDirectoryHealCoordinatorTests {
    @Test func ensureHealedBumpsRevisionOnlyWhenHealRuns() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let defaults = UserDefaults.standard
        let key = SeriesDirectoryHealCoordinator.revisionKey
        let before = defaults.integer(forKey: key)
        defer { defaults.set(before, forKey: key) }

        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "1", name: "Show S01 E01", logoURL: nil,
            groupTitle: "Serien", kind: .series, sourceID: sourceID,
            normalizedStreamKey: "show",
            seriesKey: nil, seasonNumber: nil, episodeNumber: nil, importOrder: 0
        ))
        try context.save()

        await SeriesDirectoryHealCoordinator.shared.ensureHealed(
            container: container, sourceIDs: [sourceID]
        )
        #expect(defaults.integer(forKey: key) == before &+ 1)

        let afterSuccess = defaults.integer(forKey: key)
        await SeriesDirectoryHealCoordinator.shared.ensureHealed(
            container: container, sourceIDs: [sourceID]
        )
        // Zweiter Lauf: Verzeichnis bereits aktuell → kein weiterer Bump.
        #expect(defaults.integer(forKey: key) == afterSuccess)
    }
}
