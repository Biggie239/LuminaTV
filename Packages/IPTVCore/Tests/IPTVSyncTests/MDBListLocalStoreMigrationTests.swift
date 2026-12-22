import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Migration des lokalen Stores um die MDBList-Tabelle (B-909): Sie kommt additiv dazu, der
/// Bestand von 2.0 (samt TMDB-Tabellen) bleibt lesbar. Der Weg ist der der App: die benannte
/// Configuration „local“ aus `ModelContainerFactory.makeLocalConfiguration`, nur an einem Wegwerf-Ort.
@Suite struct MDBListLocalStoreMigrationTests {
    /// Die Stelle von `CachedMDBListRating` in `ModelContainerFactory.localTypes` (0-basiert), wie sie
    /// mit B-909 festgeschrieben wurde. Spätere Tabellen (B-904: `CachedEPGChannelIcon`) hängen dahinter.
    static let mdblistPosition = 22

    @Test func anExistingLocalStoreOpensAfterAddingTheMDBListTable() throws {
        let directory = URL.temporaryDirectory.appending(path: "mdblist-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")

        // Stand 2.0 vor B-909: das lokale Schema ohne die MDBList-Tabelle, unter demselben Namen wie in der App.
        let mdblist = ObjectIdentifier(CachedMDBListRating.self)
        let oldSchema = Schema(ModelContainerFactory.localTypes.filter { ObjectIdentifier($0) != mdblist })
        #expect(oldSchema.entities.count == ModelContainerFactory.localSchema.entities.count - 1)
        do {
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("local", schema: oldSchema, url: storeURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
            let title = CachedTMDBTitle(tmdbID: 603, mediaTypeRawValue: "movie", searchKey: "movie|matrix")
            title.plotDeu = "Bestand"
            context.insert(title)
            try context.save()
        }

        // Neu: genau die Configuration der App, nur mit anderem Ort.
        do {
            let container = try ModelContainer(
                for: ModelContainerFactory.localSchema,
                configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
            )
            let context = ModelContext(container)

            #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
            #expect(try context.fetch(FetchDescriptor<CachedTMDBTitle>()).map(\.plotDeu) == ["Bestand"])
            #expect(try context.fetchCount(FetchDescriptor<CachedMDBListRating>()) == 0)

            context.insert(CachedMDBListRating(
                tmdbID: 603, mediaTypeRawValue: "movie", payload: Data("{}".utf8), payloadVersion: 1
            ))
            context.insert(CachedMDBListRating(tmdbID: 603, mediaTypeRawValue: "tv", isUnknown: true))
            try context.save()
        }

        // Erneut öffnen: Neues und Altes sind lesbar.
        let reopened = try ModelContainer(
            for: ModelContainerFactory.localSchema,
            configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        let context = ModelContext(reopened)
        let rows = try context.fetch(FetchDescriptor<CachedMDBListRating>(sortBy: [SortDescriptor(\.workKey)]))
        #expect(rows.map(\.workKey) == ["movie:603", "tv:603"])
        #expect(rows.map(\.isUnknown) == [false, true])
        #expect(try context.fetch(FetchDescriptor<CachedTMDBTitle>()).map(\.plotDeu) == ["Bestand"])
        #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
    }

    @Test func theTableIsLocalAndNeverSynchronized() {
        let id = ObjectIdentifier(CachedMDBListRating.self)
        #expect(ModelContainerFactory.localTypes.contains { ObjectIdentifier($0) == id })
        #expect(!ModelContainerFactory.syncedTypes.contains { ObjectIdentifier($0) == id })
        // Die Absicht dieser Zeile war „additiv anhängen“, nicht „für immer der letzte Typ“ (B-904,
        // Nachtrag A2): Die Liste bis einschließlich der MDBList-Tabelle ist ein unveränderter
        // Anfang von `localTypes`; neue Tabellen stehen dahinter. Die Stelle der MDBList-Tabelle
        // (0-basiert) ist festgeschrieben — wer davor einfügt oder umordnet, fällt hier durch.
        let types = ModelContainerFactory.localTypes
        #expect(types.firstIndex { ObjectIdentifier($0) == id } == Self.mdblistPosition, "Position bleibt")
        #expect(types.count > Self.mdblistPosition, "die Liste reicht mindestens bis zur MDBList-Tabelle")
    }

    @Test func theTableIsPartOfTheCatalogResetPartition() {
        let id = ObjectIdentifier(CachedMDBListRating.self)
        #expect(AppResetLocalCoverage.catalogTypes.contains(id))
        #expect(!AppResetLocalCoverage.downloadTypes.contains(id))
    }
}
