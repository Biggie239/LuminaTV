import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Nachbau von `CachedChannel` und `CachedSeries` VOR B-908: dieselben Felder, aber **ohne**
/// `titleKey` und ohne den neuen Index. Der Trick liegt im Namen (siehe `Vorgaenger` in
/// `EnrichmentAlternateKeySchemaTests`): SwiftData benennt die Tabelle nach dem unqualifizierten
/// Typnamen, ein verschachtelter Typ trägt also denselben Tabellennamen wie das Produktionsmodell.
enum VorgaengerKatalog {
    @Model
    final class CachedChannel {
        #Index<CachedChannel>(
            [\.sourceID, \.kindRawValue, \.generation, \.groupTitle, \.name],
            [\.streamID],
            [\.sourceID, \.kindRawValue, \.streamID],
            [\.sourceID, \.generation]
        )

        var streamID: String = ""
        var name: String = ""
        var sortTitle: String = ""
        var logoURL: String?
        var groupTitle: String?
        var tvgID: String?
        var streamURL: String?
        var kindRawValue: String = "live"
        var containerExtension: String?
        var normalizedStreamKey: String?
        var sourceID: UUID?
        var seriesKey: String?
        var seasonNumber: Int?
        var episodeNumber: Int?
        var providerAddedAt: Date?
        var importOrder: Int = 0
        var generation: UUID?
        var firstSeenAt: Date?
        var epgName: String?
        var epgShiftSeconds: Int?
        var channelSortNumber: Int = Int(Int32.max)
        var isRadio: Bool = false
        var archiveDays: Int = 0
        var plot: String?
        var providerTMDBID: Int?
        var providerRating: String?

        init(streamID: String, name: String, kindRawValue: String, sourceID: UUID, generation: UUID?, importOrder: Int) {
            self.streamID = streamID
            self.name = name
            self.sortTitle = name
            self.kindRawValue = kindRawValue
            self.sourceID = sourceID
            self.generation = generation
            self.importOrder = importOrder
        }
    }

    @Model
    final class CachedSeries {
        #Index<CachedSeries>([\.sourceID, \.generation])

        var sourceID: UUID?
        var groupTitle: String?
        var seriesKey: String = ""
        var displayTitle: String = ""
        var sortTitle: String = ""
        var logoURL: String?
        var episodeCount: Int = 0
        var importOrder: Int = 0
        var firstSeenAt: Date?
        var generation: UUID?
        var plot: String?

        init(sourceID: UUID, groupTitle: String, seriesKey: String, displayTitle: String, generation: UUID?) {
            self.sourceID = sourceID
            self.groupTitle = groupTitle
            self.seriesKey = seriesKey
            self.displayTitle = displayTitle
            self.sortTitle = displayTitle
            self.generation = generation
        }
    }
}

/// B-908 P2: Die neue Spalte `titleKey` kommt als **Lightweight-Migration** auf bestehende Stores —
/// Vorgabewert leer, der Stempel fehlt, die Quelle gilt als nicht zusammengefasst, bis
/// `TitleKeyReheal` gelaufen ist. Der Bestandsweg wird wirklich gelaufen: Ein Store mit dem alten
/// Schema wird angelegt, befüllt, geschlossen und mit dem Schema der App geöffnet (derselbe Weg
/// wie `MDBListLocalStoreMigrationTests`).
@Suite struct TitleKeyStoreMigrationTests {
    @Test func derNachbauIstWirklichDerVorgaengerUndKenntDieSpalteNicht() {
        let alt = Schema([VorgaengerKatalog.CachedChannel.self, VorgaengerKatalog.CachedSeries.self]).entities
        let neu = Schema([IPTVModels.CachedChannel.self, IPTVModels.CachedSeries.self]).entities
        #expect(alt.map(\.name).sorted() == neu.map(\.name).sorted(), "gleiche Tabellennamen, sonst belegt nichts")
        for (old, new) in zip(alt.sorted { $0.name < $1.name }, neu.sorted { $0.name < $1.name }) {
            let oldNames = Set(old.attributes.map(\.name))
            let newNames = Set(new.attributes.map(\.name))
            #expect(!oldNames.contains("titleKey"))
            #expect(newNames.contains("titleKey"))
            #expect(oldNames.isSubset(of: newNames), "nur eine Spalte kommt dazu")
        }
    }

    @Test func einBestandsStoreOeffnetMitDerNeuenSpalteUndWirdNachgerechnet() async throws {
        let directory = URL.temporaryDirectory.appending(path: "titlekey-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")
        let sourceID = UUID()

        try Self.writeLegacyStore(at: storeURL, sourceID: sourceID)

        // Neu: genau die Configurations der App (synchronisiert + lokal), nur an einem Wegwerf-Ort.
        // Der lokale Store ist der migrierte; die Quelle (synchronisiert) kommt neu dazu, weil der
        // Reheal ihre Lebensdauer an der Schreibstelle prüft.
        let container = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: ModelContainerFactory.makeSyncedConfiguration(
                syncEnabled: false, url: directory.appending(path: "synced.store")
            ),
            ModelContainerFactory.makeLocalConfiguration(url: storeURL)
        )
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Alt")
        source.id = sourceID
        context.insert(source)
        try context.save()
        let channels = try context.fetch(FetchDescriptor<CachedChannel>(sortBy: [SortDescriptor(\.importOrder)]))
        #expect(channels.map(\.streamID) == ["a", "b"])
        #expect(channels.allSatisfy { $0.titleKey.isEmpty }, "Vorgabewert leer")
        #expect(try context.fetch(FetchDescriptor<CachedSeries>()).allSatisfy { $0.titleKey.isEmpty })

        // Stempel fehlt: Die Quelle gilt als nicht zusammengefasst, die Lesewege liefern nichts.
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(meta.vodTitleKeyVersion == 0 && meta.seriesTitleKeyVersion == 0)
        #expect(!meta.hasCurrentTitleKeys(for: .vod))
        #expect(try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: .vod, in: context) == false)
        #expect(try TitleVersionLookup.versions(
            in: context, scope: .init(sourceID: sourceID, kind: .vod, titleKey: "n:matrix|1999"),
            hiddenKeys: [], locks: .off
        ).isEmpty)

        // Nachrechnen: Kennungen und Stempel, danach gruppiert der Lesezugang.
        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await repo.rehealTitleKeysIfNeeded(sourceID: sourceID)
        let fresh = ModelContext(container)
        let rehealed = try fresh.fetch(FetchDescriptor<CachedChannel>(sortBy: [SortDescriptor(\.importOrder)]))
        #expect(rehealed[0].titleKey.hasPrefix("n:") && rehealed[0].titleKey == rehealed[1].titleKey)
        let versions = try TitleVersionLookup.versions(
            in: fresh, scope: .init(sourceID: sourceID, kind: .vod, titleKey: rehealed[0].titleKey),
            hiddenKeys: [], locks: .off
        )
        #expect(versions.map(\.streamID) == ["a", "b"])
    }

    /// Stand vor B-908: das lokale Schema mit den Vorgänger-Modellen, unter dem Namen der App.
    private static func writeLegacyStore(at storeURL: URL, sourceID: UUID) throws {
        let replaced: Set<ObjectIdentifier> = [
            ObjectIdentifier(IPTVModels.CachedChannel.self), ObjectIdentifier(IPTVModels.CachedSeries.self)
        ]
        var oldTypes: [any PersistentModel.Type] = ModelContainerFactory.localTypes.filter {
            !replaced.contains(ObjectIdentifier($0))
        }
        oldTypes += [VorgaengerKatalog.CachedChannel.self, VorgaengerKatalog.CachedSeries.self]
        let oldSchema = Schema(oldTypes)
        do {
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("local", schema: oldSchema, url: storeURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(VorgaengerKatalog.CachedChannel(
                streamID: "a", name: "Matrix (1999)", kindRawValue: "vod", sourceID: sourceID, generation: nil,
                importOrder: 0
            ))
            context.insert(VorgaengerKatalog.CachedChannel(
                streamID: "b", name: "Matrix (1999)", kindRawValue: "vod", sourceID: sourceID, generation: nil,
                importOrder: 1
            ))
            context.insert(VorgaengerKatalog.CachedSeries(
                sourceID: sourceID, groupTitle: "G", seriesKey: "k", displayTitle: "Serie (2020)", generation: nil
            ))
            context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date()))
            try context.save()
        }

    }
}
