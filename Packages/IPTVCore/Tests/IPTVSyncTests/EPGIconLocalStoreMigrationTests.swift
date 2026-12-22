import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Migration des lokalen Stores um die Logo-Tabelle (B-904, Nachtrag A2): Sie kommt additiv dazu,
/// ein **befüllter** Alt-Store öffnet und liefert seinen Bestand unverändert. Der Weg ist der der
/// App: die benannte Configuration „local“ aus `ModelContainerFactory.makeLocalConfiguration`, nur
/// an einem Wegwerf-Ort.
@Suite struct EPGIconLocalStoreMigrationTests {
    private func makeDirectory() throws -> URL {
        let directory = URL.temporaryDirectory.appending(path: "epg-icon-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Schreibt den Stand vor B-904: das lokale Schema ohne die Logo-Tabelle, unter demselben Namen
    /// wie in der App, befüllt mit Bestand aus allen betroffenen Bereichen.
    private func writeOldStore(at storeURL: URL, sourceID: UUID, generation: UUID) throws {
        let icon = ObjectIdentifier(CachedEPGChannelIcon.self)
        let oldSchema = Schema(ModelContainerFactory.localTypes.filter { ObjectIdentifier($0) != icon })
        #expect(oldSchema.entities.count == ModelContainerFactory.localSchema.entities.count - 1)
        let container = try ModelContainer(
            for: oldSchema,
            configurations: ModelConfiguration("local", schema: oldSchema, url: storeURL, cloudKitDatabase: .none)
        )
        let context = ModelContext(container)
        context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
        context.insert(CachedProgramme(
            channelTvgID: "ard.de", title: "Tagesschau",
            start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000),
            sourceID: sourceID, generation: generation
        ))
        context.insert(CachedEPGChannelName(
            displayName: "Das Erste", channelTvgID: "ard.de", sourceID: sourceID, generation: generation
        ))
        context.insert(CachedMDBListRating(
            tmdbID: 603, mediaTypeRawValue: "movie", payload: Data("{}".utf8), payloadVersion: 1
        ))
        context.insert(CachedSourceMeta(
            sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 5_000),
            activeProgrammeGeneration: generation
        ))
        try context.save()
    }

    @Test func aPopulatedLocalStoreWithoutTheIconTableOpensAndKeepsItsData() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")
        let sourceID = UUID()
        let generation = UUID()
        try writeOldStore(at: storeURL, sourceID: sourceID, generation: generation)

        // Die Probe der App (`probeLocalStore`) öffnet den Alt-Store mit dem neuen Schema.
        #expect(ModelContainerFactory.probeLocalStore(
            configuration: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        ) == .opens)

        // Neu: genau die Configuration der App. Altbestand lesen, dann die neue Tabelle benutzen.
        do {
            let container = try ModelContainer(
                for: ModelContainerFactory.localSchema,
                configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
            )
            let context = ModelContext(container)
            #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
            #expect(try context.fetch(FetchDescriptor<CachedProgramme>()).map(\.title) == ["Tagesschau"])
            #expect(try context.fetch(FetchDescriptor<CachedEPGChannelName>()).map(\.displayName) == ["Das Erste"])
            #expect(try context.fetchCount(FetchDescriptor<CachedMDBListRating>()) == 1)
            #expect(try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: context) == generation)
            #expect(try context.fetchCount(FetchDescriptor<CachedEPGChannelIcon>()) == 0)

            context.insert(CachedEPGChannelIcon(
                channelTvgID: "ard.de", iconURL: "https://l.example/ard.png", sourceID: sourceID, generation: generation
            ))
            try context.save()
        }

        // Erneut öffnen: Neues und Altes sind lesbar.
        let reopened = try ModelContainer(
            for: ModelContainerFactory.localSchema,
            configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        let context = ModelContext(reopened)
        #expect(try context.fetch(FetchDescriptor<CachedEPGChannelIcon>()).map(\.iconURL) == ["https://l.example/ard.png"])
        #expect(try context.fetch(FetchDescriptor<CachedProgramme>()).map(\.title) == ["Tagesschau"])
    }

    /// Grenzliste Nr. 7: Die Tabelle ist lokal, am Ende der lokalen Liste angehängt und nie synchronisiert.
    @Test func theIconTableIsLocalAppendedAndNeverSynchronized() {
        let id = ObjectIdentifier(CachedEPGChannelIcon.self)
        #expect(ModelContainerFactory.localTypes.contains { ObjectIdentifier($0) == id })
        #expect(!ModelContainerFactory.syncedTypes.contains { ObjectIdentifier($0) == id })
        // B-907 hängt die Abschnittstabelle dahinter; die Stelle des Icons (direkt nach MDBList) bleibt.
        let types = ModelContainerFactory.localTypes
        #expect(types.firstIndex { ObjectIdentifier($0) == id } == MDBListLocalStoreMigrationTests.mdblistPosition + 1)
        #expect(!ModelContainerFactory.syncedSchema.entities.contains { $0.name == "CachedEPGChannelIcon" })
        #expect(AppResetLocalCoverage.catalogTypes.contains(id))
        #expect(!AppResetLocalCoverage.downloadTypes.contains(id))
    }
}
