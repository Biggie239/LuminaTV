import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Registrierung und Migrationssicherheit von `CachedSeriesEpisodeList` (B-823).
@Suite struct SeriesEpisodeListSchemaTests {

    /// Rein lokal, nie in `syncedTypes`: Die Liste gehört dem Anbieter dieses Geräts (Regel 3).
    @Test func episodeListIsLocalOnlyAndCoveredByTheCatalogReset() {
        let type = ObjectIdentifier(CachedSeriesEpisodeList.self)
        #expect(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) }.contains(type))
        #expect(!ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) }.contains(type))
        #expect(AppResetLocalCoverage.catalogTypes.contains(type))
        #expect(!AppResetLocalCoverage.downloadTypes.contains(type))
    }

    /// Ein Bestands-Store ohne die Tabelle öffnet nach der additiven Erweiterung mit intaktem
    /// Altbestand, die neue Tabelle kommt leer an und ist benutzbar.
    @Test func anExistingLocalStoreOpensAfterAddingTheEpisodeList() throws {
        let directory = URL.temporaryDirectory.appending(path: "episode-list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appending(path: "local.store")

        let oldTypes = ModelContainerFactory.localTypes.filter {
            ObjectIdentifier($0) != ObjectIdentifier(CachedSeriesEpisodeList.self)
        }
        let oldSchema = Schema(oldTypes)
        do {
            let container = try ModelContainer(
                for: oldSchema, configurations: ModelConfiguration(schema: oldSchema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
            try context.save()
        }

        let newSchema = ModelContainerFactory.localSchema
        let container = try ModelContainer(
            for: newSchema, configurations: ModelConfiguration(schema: newSchema, url: storeURL)
        )
        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>()) == 0)

        context.insert(CachedSeriesEpisodeList(sourceID: UUID(), seriesID: "42"))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>()) == 1)
    }
}
