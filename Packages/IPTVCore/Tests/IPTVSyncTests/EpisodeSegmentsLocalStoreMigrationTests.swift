import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Migration des lokalen Stores um die Abschnittstabelle (B-907 PR 2): Sie kommt additiv dazu, der Bestand
/// bleibt lesbar. Der Weg ist der der App: die benannte Configuration „local“ aus
/// `ModelContainerFactory.makeLocalConfiguration`, nur an einem Wegwerf-Ort.
@Suite struct EpisodeSegmentsLocalStoreMigrationTests {
    @Test func anExistingLocalStoreOpensAfterAddingTheSegmentsTable() throws {
        let directory = URL.temporaryDirectory.appending(path: "segments-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")

        // Stand vor B-907: das lokale Schema ohne die Abschnittstabelle, unter demselben Namen wie in der App.
        let segmentsID = ObjectIdentifier(CachedEpisodeSegments.self)
        let oldSchema = Schema(ModelContainerFactory.localTypes.filter { ObjectIdentifier($0) != segmentsID })
        #expect(oldSchema.entities.count == ModelContainerFactory.localSchema.entities.count - 1)
        do {
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("local", schema: oldSchema, url: storeURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
            context.insert(CachedMDBListRating(tmdbID: 603, mediaTypeRawValue: "movie", isUnknown: true))
            try context.save()
        }

        // Neu: genau die Configuration der App, nur mit anderem Ort.
        let source = UUID()
        do {
            let container = try ModelContainer(
                for: ModelContainerFactory.localSchema,
                configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
            )
            let context = ModelContext(container)
            #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
            #expect(try context.fetchCount(FetchDescriptor<CachedMDBListRating>()) == 1)
            #expect(try context.fetchCount(FetchDescriptor<CachedEpisodeSegments>()) == 0)

            let row = CachedEpisodeSegments(
                sourceID: source, streamID: "ep-1", imdbID: "tt0123456", season: 2, episode: 3, resultKind: .found
            )
            row.setSegments(EpisodeSegments(intro: SkipSegment(kind: .intro, start: 12, end: 58), introSubmissionCount: 2))
            context.insert(row)
            try context.save()
        }

        // Erneut öffnen: Neues und Altes sind lesbar.
        let reopened = try ModelContainer(
            for: ModelContainerFactory.localSchema,
            configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        let context = ModelContext(reopened)
        let rows = try context.fetch(FetchDescriptor<CachedEpisodeSegments>())
        #expect(rows.map(\.streamID) == ["ep-1"])
        #expect(rows.first?.sourceID == source)
        #expect(rows.first?.segments.intro == SkipSegment(kind: .intro, start: 12, end: 58))
        #expect(rows.first?.reference == EpisodeSegmentReference(imdbID: "tt0123456", season: 2, episode: 3))
        #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
        #expect(try context.fetchCount(FetchDescriptor<CachedMDBListRating>()) == 1)
    }

    /// Die Tabelle ist lokal, am Ende der lokalen Liste angehängt und nie synchronisiert.
    @Test func theTableIsLocalAppendedAndNeverSynchronized() {
        let id = ObjectIdentifier(CachedEpisodeSegments.self)
        #expect(ModelContainerFactory.localTypes.contains { ObjectIdentifier($0) == id })
        #expect(!ModelContainerFactory.syncedTypes.contains { ObjectIdentifier($0) == id })
        // B-908 P3 hängt die Fassungswahl dahinter; die Abschnittstabelle steht direkt davor. Relativ
        // geprüft (B-905 Stufe 2 hängt weitere Tabellen an): unmittelbar vor `TitleVersionChoice`.
        let types = ModelContainerFactory.localTypes
        let segments = types.firstIndex { ObjectIdentifier($0) == id }
        let choice = types.firstIndex { ObjectIdentifier($0) == ObjectIdentifier(TitleVersionChoice.self) }
        #expect(segments != nil && choice != nil && segments.map { $0 + 1 } == choice)
        #expect(!ModelContainerFactory.syncedSchema.entities.contains { $0.name == "CachedEpisodeSegments" })
    }

    @Test func theTableIsPartOfTheCatalogResetPartition() {
        let id = ObjectIdentifier(CachedEpisodeSegments.self)
        #expect(AppResetLocalCoverage.catalogTypes.contains(id))
        #expect(!AppResetLocalCoverage.downloadTypes.contains(id))
    }

    @Test func theTableIsListedInTheResetWriteCoverage() {
        let id = ObjectIdentifier(CachedEpisodeSegments.self)
        let forms = ResetWriteCoverage.byType.filter { $0.typeID == id }.map(\.form)
        #expect(forms == [.getorterTrichter("EpisodeSegmentService")])
    }

    @Test func theTableHasNoUniqueAttributeAndOneIndexOnSourceAndStream() throws {
        let entity = try #require(ModelContainerFactory.localSchema.entities.first { $0.name == "CachedEpisodeSegments" })
        #expect(entity.uniquenessConstraints.isEmpty)
        #expect(entity.indices.contains { $0.contains { String(describing: $0).contains("sourceID") } })
    }
}
