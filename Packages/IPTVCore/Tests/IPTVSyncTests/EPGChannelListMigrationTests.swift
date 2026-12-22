import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Eingefrorener Nachbau von `CachedSourceMeta` VOR B-905 Stufe 2: dieselben gespeicherten Felder,
/// aber **ohne** `programmeChannelListGeneration` (Trick wie `VorgaengerKatalog`: der unqualifizierte
/// Typname ergibt dieselbe Tabelle). Der Alt-Store entsteht damit aus dem Vorgängermodell und nicht
/// durch Herausfiltern aus den heutigen Typen — sonst stünde das neue Feld schon im „alten" Schema und
/// die Migration wäre nur zur Hälfte geprüft (Plan §21.12 P2).
enum VorgaengerKennungsliste {
    @Model
    final class CachedSourceMeta {
        var sourceID: UUID = UUID()
        var lastRefreshedAt: Date = Date()
        var activeProgrammeGeneration: UUID?
        var activeLiveChannelGeneration: UUID?
        var activeVodChannelGeneration: UUID?
        var activeSeriesChannelGeneration: UUID?
        var liveSortTitleVersion: Int = 0
        var liveHasChannelNumbers: Bool = false
        var vodSortTitleVersion: Int = 0
        var seriesSortTitleVersion: Int = 0
        var vodTitleKeyVersion: Int = 0
        var seriesTitleKeyVersion: Int = 0
        var seriesDirectoryTitleKeyVersion: Int = 0
        var playlistIdentityDigest: String?
        var accountDigest: String?
        var maxConnections: Int?
        var connectionLimitCheckedAt: Date?
        var subscriptionExpiresAt: Date?
        var subscriptionIsTrial: Bool = false
        var episodeMemoryTrackedSinceDate: Date?
        var epgOriginRaw: String?
        var lastProgrammeRefreshAt: Date?
        var lastProgrammeAttemptAt: Date?
        var lastProgrammeAttemptID: UUID?
        var lastProgrammeFailureRaw: String?
        var serverTimeZoneID: String?

        init(sourceID: UUID, lastRefreshedAt: Date, activeProgrammeGeneration: UUID?) {
            self.sourceID = sourceID
            self.lastRefreshedAt = lastRefreshedAt
            self.activeProgrammeGeneration = activeProgrammeGeneration
        }
    }
}

/// B-905 Stufe 2: Die neue lokale Tabelle und das neue Feld kommen **additiv** auf einen befüllten
/// Store aus dem Vorgängerstand, in dem **beides fehlt** (Plan §21.12 P2).
@Suite struct EPGChannelListMigrationTests {
    private func makeDirectory() throws -> URL {
        let directory = URL.temporaryDirectory.appending(path: "epg-list-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func oldSchema() -> Schema {
        let skipped: Set<ObjectIdentifier> = [
            ObjectIdentifier(CachedEPGChannelList.self), ObjectIdentifier(IPTVModels.CachedSourceMeta.self)
        ]
        var types = ModelContainerFactory.localTypes.filter { !skipped.contains(ObjectIdentifier($0)) }
        types.append(VorgaengerKennungsliste.CachedSourceMeta.self)
        return Schema(types)
    }

    /// Der Nachbau ist wirklich der Vorgänger: gleiche Tabelle, genau das neue Feld fehlt, nichts
    /// wurde umbenannt, und die Listentabelle gibt es im alten Schema nicht.
    @Test func theReplicaIsTheRealPredecessorAndMissesExactlyTheNewTableAndField() throws {
        let old = oldSchema()
        let oldMeta = try #require(old.entities.first { $0.name == "CachedSourceMeta" })
        let newMeta = try #require(ModelContainerFactory.localSchema.entities.first { $0.name == "CachedSourceMeta" })
        let oldNames = Set(oldMeta.attributes.map(\.name))
        let newNames = Set(newMeta.attributes.map(\.name))
        #expect(newNames.subtracting(oldNames) == ["programmeChannelListGeneration"])
        #expect(oldNames.isSubset(of: newNames))
        #expect(!old.entities.contains { $0.name == "CachedEPGChannelList" })
        #expect(ModelContainerFactory.localSchema.entities.contains { $0.name == "CachedEPGChannelList" })
    }

    private func writeOldStore(at url: URL, sourceID: UUID, generation: UUID) throws {
        let schema = oldSchema()
        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration("local", schema: schema, url: url, cloudKitDatabase: .none)
        )
        let context = ModelContext(container)
        context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
        context.insert(CachedProgramme(
            channelTvgID: "ard.de", title: "Tagesschau",
            start: Date(timeIntervalSince1970: 4_000_000_000), stop: Date(timeIntervalSince1970: 4_000_001_000),
            sourceID: sourceID, generation: generation
        ))
        context.insert(VorgaengerKennungsliste.CachedSourceMeta(
            sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 5_000), activeProgrammeGeneration: generation
        ))
        try context.save()
    }

    /// Neuimport über den Produktionsweg auf dem alten Store: Die Listenzeile entsteht unter der neuen
    /// Generation.
    private func reimport(in directory: URL, storeURL: URL, sourceID: UUID) async throws {
        let synced = ModelContainerFactory.makeSyncedConfiguration(
            syncEnabled: false, url: directory.appending(path: "synced.store")
        )
        let full = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: synced, ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        try seedSource(sourceID: sourceID, in: full)
        let cache = ChannelCacheRepository.make(modelContainer: full)
        let base = Date(timeIntervalSince1970: 4_000_000_000)
        try await cache.replaceProgrammes(sourceID: sourceID, [CachedProgrammeDTO(
            channelTvgID: "zdf.de", title: "heute", start: base, stop: base.addingTimeInterval(1_800)
        )])
    }

    @Test func aPopulatedPredecessorStoreOpensKeepsItsDataAndStartsWithoutAMark() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")
        let sourceID = UUID()
        let generation = UUID()
        try writeOldStore(at: storeURL, sourceID: sourceID, generation: generation)

        #expect(ModelContainerFactory.probeLocalStore(
            configuration: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        ) == .opens)

        do {
            let container = try ModelContainer(
                for: ModelContainerFactory.localSchema,
                configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
            )
            let context = ModelContext(container)
            // Alter Marker, alte Sendung, alter Kanal sind da; die Marke ist nil; die Tabelle ist leer.
            #expect(try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: context) == generation)
            let meta = try #require(try context.fetch(FetchDescriptor<IPTVModels.CachedSourceMeta>()).first)
            #expect(meta.activeProgrammeGeneration == generation)
            #expect(meta.programmeChannelListGeneration == nil)
            #expect(meta.lastRefreshedAt == Date(timeIntervalSince1970: 5_000))
            #expect(try context.fetch(FetchDescriptor<CachedProgramme>()).map(\.title) == ["Tagesschau"])
            #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["existing-channel"])
            #expect(try context.fetchCount(FetchDescriptor<CachedEPGChannelList>()) == 0)
        }

        try await reimport(in: directory, storeURL: storeURL, sourceID: sourceID)

        // Erneut öffnen: Liste vorhanden, gültig und unter der neuen aktiven Generation.
        let reopened = try ModelContainer(
            for: ModelContainerFactory.localSchema,
            configurations: ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        let context = ModelContext(reopened)
        let active = try #require(try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: context))
        #expect(active != generation)
        let lists = try context.fetch(FetchDescriptor<CachedEPGChannelList>())
        #expect(lists.map(\.generation) == [active])
        let row = try #require(lists.first)
        let list = try #require(EPGChannelList(
            formatVersion: row.formatVersion, entryCount: row.entryCount, entries: row.entries
        ))
        #expect(row.entryCount == 1 && list.mayHaveRows("zdf.de", after: Date(timeIntervalSince1970: 4_000_000_000)))
    }

    /// Die Tabelle ist lokal, am Ende der lokalen Liste und nie synchronisiert (Regeln 3 und 5).
    @Test func theListTableIsLocalAppendedLastAndNeverSynchronized() {
        let id = ObjectIdentifier(CachedEPGChannelList.self)
        #expect(ModelContainerFactory.localTypes.last.map { ObjectIdentifier($0) } == id)
        #expect(!ModelContainerFactory.syncedTypes.contains { ObjectIdentifier($0) == id })
        #expect(!ModelContainerFactory.syncedSchema.entities.contains { $0.name == "CachedEPGChannelList" })
        #expect(ModelContainerFactory.localSchema.entities.first { $0.name == "CachedEPGChannelList" }?.uniquenessConstraints.isEmpty == true)
        // Nur die lokalen Typen: Der synchronisierte Teil kennt weder die Tabelle noch das Feld.
        #expect(!ModelContainerFactory.syncedSchema.entities.contains { entity in
            entity.attributes.contains { $0.name == "programmeChannelListGeneration" }
        })
    }
}
