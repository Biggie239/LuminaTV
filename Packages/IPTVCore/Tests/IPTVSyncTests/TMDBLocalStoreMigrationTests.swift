import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Migration des lokalen Stores von 1.4 auf 2.0 (B-902): Die beiden TMDB-Tabellen kommen additiv
/// dazu, der Altbestand bleibt. Der Weg ist der der App: die benannte Configuration „local" aus
/// `ModelContainerFactory.makeLocalConfiguration`, nur an einem Wegwerf-Ort.
@Suite struct TMDBLocalStoreMigrationTests {
    private let tmdbTypes: [ObjectIdentifier] = [
        ObjectIdentifier(CachedTMDBTitle.self), ObjectIdentifier(CachedTMDBSeason.self)
    ]

    @Test func anExistingLocalStoreOpensAfterAddingTheTMDBTables() throws {
        let directory = URL.temporaryDirectory.appending(path: "tmdb-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")

        // Stand 1.4: das lokale Schema ohne die beiden TMDB-Tabellen, unter demselben Namen wie in der App.
        let oldSchema = Schema(ModelContainerFactory.localTypes.filter { !tmdbTypes.contains(ObjectIdentifier($0)) })
        #expect(oldSchema.entities.count == ModelContainerFactory.localSchema.entities.count - 2)
        do {
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("local", schema: oldSchema, url: storeURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
            context.insert(CachedTitleEnrichment(tvdbID: 1911, mediaTypeRawValue: "movie", plotDeu: "Bestand"))
            try context.save()
        }

        // 2.0: genau die Configuration der App (Name, Schema, kein CloudKit), nur mit anderem Ort.
        do {
            let container = try ModelContainer(
                for: ModelContainerFactory.localSchema,
                configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
            )
            let context = ModelContext(container)

            #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
            #expect(try context.fetch(FetchDescriptor<CachedTitleEnrichment>()).map(\.plotDeu) == ["Bestand"])
            #expect(try context.fetchCount(FetchDescriptor<CachedTMDBTitle>()) == 0)
            #expect(try context.fetchCount(FetchDescriptor<CachedTMDBSeason>()) == 0)

            let title = CachedTMDBTitle(tmdbID: 603, mediaTypeRawValue: "movie", searchKey: "movie|matrix")
            title.plotDeu = "Neu"
            title.imdbID = "tt0133093"
            context.insert(title)
            context.insert(CachedTMDBSeason(
                tmdbID: 1396, seasonNumber: 1, payload: Data("[]".utf8), contentLanguageRawValue: "de-DE"
            ))
            try context.save()
        }

        // Erneut öffnen: Neues und Altes sind lesbar.
        let reopened = try ModelContainer(
            for: ModelContainerFactory.localSchema,
            configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        let context = ModelContext(reopened)
        let titles = try context.fetch(FetchDescriptor<CachedTMDBTitle>())
        #expect(titles.map(\.tmdbID) == [603])
        #expect(titles.first?.plotDeu == "Neu")
        #expect(titles.first?.imdbID == "tt0133093")
        #expect(try context.fetchCount(FetchDescriptor<CachedTMDBSeason>()) == 1)
        #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
        #expect(try context.fetchCount(FetchDescriptor<CachedTitleEnrichment>()) == 1)
    }

    @Test func theLocalProbeOpensAnOldStoreWithTheNewSchema() throws {
        let directory = URL.temporaryDirectory.appending(path: "tmdb-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")

        let oldSchema = Schema(ModelContainerFactory.localTypes.filter { !tmdbTypes.contains(ObjectIdentifier($0)) })
        do {
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("local", schema: oldSchema, url: storeURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "x", name: "X"))
            try context.save()
        }

        #expect(ModelContainerFactory.probeLocalStore(
            configuration: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        ) == .opens)
    }
}
