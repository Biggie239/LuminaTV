import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 1: Speicherort und Schema (Plan §3.5, §8 Nr. 10 und 15).
@Suite struct EPGSchemaTests {
    @Test func theChangeRowIsSyncedOnlyAndAppendedAtTheEnd() {
        let id = ObjectIdentifier(EPGSourceChange.self)
        #expect(ModelContainerFactory.syncedTypes.last.map { ObjectIdentifier($0) } == id)
        #expect(!ModelContainerFactory.localTypes.contains { ObjectIdentifier($0) == id })
        #expect(ModelContainerFactory.syncedSchema.entities.contains { $0.name == "EPGSourceChange" })
        #expect(!ModelContainerFactory.localSchema.entities.contains { $0.name == "EPGSourceChange" })
    }

    @Test func noCacheTypeIsSynced() {
        let cached = ModelContainerFactory.syncedTypes.map { String(describing: $0) }.filter { $0.hasPrefix("Cached") }
        #expect(cached.isEmpty)
    }

    @Test func theChangeRowCarriesNoStringBesidesKindAndName() throws {
        let entity = try #require(ModelContainerFactory.syncedSchema.entities.first { $0.name == "EPGSourceChange" })
        #expect(entity.uniquenessConstraints.isEmpty)
        let stringFields = entity.attributes.filter {
            ObjectIdentifier($0.valueType) == ObjectIdentifier(String.self)
                || ObjectIdentifier($0.valueType) == ObjectIdentifier(Optional<String>.self)
        }.map(\.name)
        #expect(Set(stringFields) == ["kindRaw", "displayName"])
        // Insbesondere gibt es kein Feld für eine Adresse.
        #expect(entity.attributes.map(\.name).filter { $0.lowercased().contains("url") }.isEmpty)
        #expect(entity.attributes.map(\.name).filter { $0.lowercased().contains("address") } == ["addressVersionID"])
    }

    @Test func kindWordsAreFrozen() {
        #expect(Set(EPGChangeKind.allCases.map(\.rawValue)) == [
            "create", "adopt", "name", "address", "enabled", "interval", "order", "delete",
            "providerEnabled", "providerInterval"
        ])
    }

    @Test func aFilledStoreOfTheOldSchemaOpensWithTheNewOne() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("epg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("synced.store")
        let sourceID = UUID()
        do {
            let oldTypes = ModelContainerFactory.syncedTypes.filter { ObjectIdentifier($0) != ObjectIdentifier(EPGSourceChange.self) }
            let oldSchema = Schema(oldTypes)
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("synced", schema: oldSchema, url: url, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            let source = Source(kind: .m3uURL, displayName: "Bestand")
            source.id = sourceID
            context.insert(source)
            try context.save()
        }
        let config = ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false, url: url)
        let container = try ModelContainer(for: ModelContainerFactory.syncedSchema, configurations: config)
        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<Source>()).map(\.id) == [sourceID])
        #expect(try context.fetchCount(FetchDescriptor<EPGSourceChange>()) == 0)
        context.insert(EPGSourceChange(entryID: UUID(), kindRaw: "create", counter: 0, createdAt: Date()))
        try context.save()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<EPGSourceChange>()) == 1)
    }

    @Test func theCloudResetDeletesTheChangeRowsObjectwise() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        for _ in 0..<3 { context.insert(EPGSourceChange(entryID: UUID(), kindRaw: "create", counter: 0, createdAt: Date())) }
        try context.save()
        #expect(AppResetSyncedCoverage.deletionOrder.contains(ObjectIdentifier(EPGSourceChange.self)))
        try AppResetSyncedCoverage.deleteAll(in: context, pageSize: 2, maxPages: 10, save: { try context.save() })
        #expect(try context.fetchCount(FetchDescriptor<EPGSourceChange>()) == 0)
    }

    @Test func theReleaseGateIsOpenInThisBuild() {
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild == true)
    }
}
