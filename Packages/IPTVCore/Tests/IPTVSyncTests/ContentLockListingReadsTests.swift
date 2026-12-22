import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 8: Der Lesepfad der Unterseite „Gesperrte Sender“ (Sendernamen). Die Tests der veralteten Kategorie-Sperren
/// entfielen mit `staleLockedGroups` (B-906 PR F); `ContentOverviewComposer` rechnet sie jetzt.
@MainActor
struct ContentLockListingReadsTests {
    private let source = UUID()

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func channel(_ container: ModelContainer, id: String, kind: ChannelKind, group: String?, name: String? = nil) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name ?? id, groupTitle: group, kind: kind, sourceID: source
        ))
    }

    // MARK: - Sendernamen

    @Test func lockedChannelNamesComeFromTheCatalog() async throws {
        let container = try makeContainer()
        channel(container, id: "7", kind: .live, group: "Sport", name: "Sport 1")
        channel(container, id: "8", kind: .live, group: "Sport", name: "Sport 2")
        try container.mainContext.save()
        let known = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let gone = LockedChannelKey(sourceID: source, kind: .live, streamID: "999")
        let names = try await CatalogSearcher.make(modelContainer: container).lockedChannelNames([known, gone])
        #expect(names == [known: "Sport 1"])
    }
}
