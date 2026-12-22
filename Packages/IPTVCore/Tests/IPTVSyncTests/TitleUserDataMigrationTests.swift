import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Nachbau von `WatchProgress` und `FavoriteChannel` VOR B-908 P3: dieselben Felder, aber **ohne**
/// `titleKey`, `seasonNumber`, `episodeNumber` und `parentSeriesStreamID` (Trick wie `VorgaengerKatalog`: derselbe
/// unqualifizierte Typname ergibt dieselbe Tabelle).
enum VorgaengerNutzerdaten {
    @Model
    final class WatchProgress {
        var id: UUID = UUID()
        var streamID: String = ""
        var positionSeconds: Double = 0
        var durationSeconds: Double = 0
        var updatedAt: Date = Date()
        var sourceID: UUID?
        var kindRawValue: String = "live"
        var profileID: UUID?
        var finished: Bool = false
        var hiddenFromContinueWatching: Bool = false
        var displayTitle: String?
        var episodeSeriesTitle: String?
        var containerExtension: String?

        init(streamID: String, sourceID: UUID, kindRawValue: String, position: Double) {
            self.streamID = streamID
            self.sourceID = sourceID
            self.kindRawValue = kindRawValue
            self.positionSeconds = position
        }
    }

    @Model
    final class FavoriteChannel {
        var id: UUID = UUID()
        var channelStreamID: String = ""
        var sourceID: UUID?
        var kindRawValue: String = "live"
        var sortIndex: Int = 0
        var addedAt: Date = Date()
        var seriesKey: String?
        var seriesGroupTitle: String?
        var migratedFromStreamID: String?
        var profileID: UUID?

        init(channelStreamID: String, sourceID: UUID, kindRawValue: String) {
            self.channelStreamID = channelStreamID
            self.sourceID = sourceID
            self.kindRawValue = kindRawValue
        }
    }
}

/// B-908 P3: Die fünf neuen synchronisierten Felder und die neue lokale Tabelle kommen **additiv**
/// auf bestehende Stores (Regel 5). Der Bestandsweg wird wirklich gelaufen: Stores mit dem alten
/// Schema werden angelegt, befüllt, geschlossen und mit dem Schema der App geöffnet.
@Suite struct TitleUserDataMigrationTests {
    @Test func derNachbauIstWirklichDerVorgaengerUndKenntNurDieNeuenFelderNicht() {
        let alt = Schema([VorgaengerNutzerdaten.WatchProgress.self, VorgaengerNutzerdaten.FavoriteChannel.self])
        let neu = Schema([IPTVModels.WatchProgress.self, IPTVModels.FavoriteChannel.self])
        #expect(alt.entities.map(\.name).sorted() == neu.entities.map(\.name).sorted())
        let added: [String: Set<String>] = [
            "WatchProgress": ["titleKey", "seasonNumber", "episodeNumber", "parentSeriesStreamID"],
            "FavoriteChannel": ["titleKey"]
        ]
        for old in alt.entities {
            let new = neu.entities.first { $0.name == old.name }
            let oldNames = Set(old.attributes.map(\.name))
            let newNames = Set(new?.attributes.map(\.name) ?? [])
            #expect(newNames.subtracting(oldNames) == added[old.name], "genau die geplanten Felder kommen dazu")
            #expect(oldNames.isSubset(of: newNames), "nichts entfernt oder umbenannt")
        }
    }

    @Test func einBestandsStoreOeffnetMitDenNeuenFeldernUndBehaeltSeineZeilen() throws {
        let directory = URL.temporaryDirectory.appending(path: "userdata-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let syncedURL = directory.appending(path: "synced.store")
        let localURL = directory.appending(path: "local.store")
        let source = UUID()

        try Self.writeLegacyStores(syncedURL: syncedURL, localURL: localURL, source: source)

        // Neu: genau die Configurations der App.
        let container = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false, url: syncedURL),
            ModelContainerFactory.makeLocalConfiguration(url: localURL)
        )
        let context = ModelContext(container)
        let progress = try #require(try context.fetch(FetchDescriptor<WatchProgress>()).first)
        #expect(progress.streamID == "42" && progress.positionSeconds == 600)
        #expect(progress.titleKey == nil && progress.seasonNumber == nil && progress.episodeNumber == nil)
        #expect(progress.parentSeriesStreamID == nil, "U2: das fünfte Feld ist neu und anfangs leer")
        let favorite = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first)
        #expect(favorite.channelStreamID == "42" && favorite.titleKey == nil)
        #expect(try context.fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
        #expect(try context.fetch(FetchDescriptor<CachedChannel>()).map(\.streamID) == ["42"])

        // Die neuen Felder sind über den Trichter schreibbar und überstehen ein Neuöffnen. Bei
        // geschlossenem Gate (Vorgabe) bleibt die Bestandszeile unberührt.
        TitleGroupingReleaseGate.$testOverride.withValue(false) {
            #expect(!SyncedTitleFields.fill(progress, titleKey: "t:603", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p"))
            #expect(!SyncedTitleFields.fill(favorite, titleKey: "t:603"))
        }
        #expect(progress.titleKey == nil && progress.parentSeriesStreamID == nil && favorite.titleKey == nil)
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            _ = SyncedTitleFields.fill(progress, titleKey: "t:603", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p")
            _ = SyncedTitleFields.fill(favorite, titleKey: "t:603")
        }
        context.insert(TitleVersionChoice(sourceID: source, kind: .vod, titleKey: "t:603", anchorStreamID: "42"))
        try context.save()
        let fresh = ModelContext(container)
        #expect(try fresh.fetch(FetchDescriptor<WatchProgress>()).first?.titleKey == "t:603")
        #expect(try fresh.fetch(FetchDescriptor<WatchProgress>()).first?.episodeNumber == 2)
        #expect(try fresh.fetch(FetchDescriptor<WatchProgress>()).first?.parentSeriesStreamID == "p")
        #expect(try fresh.fetch(FetchDescriptor<FavoriteChannel>()).first?.titleKey == "t:603")
        #expect(try fresh.fetch(FetchDescriptor<TitleVersionChoice>()).first?.anchorStreamID == "42")
    }

    /// Stand vor P3: synchronisierter Store mit den Vorgängertypen, lokaler Store ohne Fassungswahl.
    private static func writeLegacyStores(syncedURL: URL, localURL: URL, source: UUID) throws {
        do {
            let swapped: Set<ObjectIdentifier> = [
                ObjectIdentifier(IPTVModels.WatchProgress.self), ObjectIdentifier(IPTVModels.FavoriteChannel.self)
            ]
            var oldTypes = ModelContainerFactory.syncedTypes.filter { !swapped.contains(ObjectIdentifier($0)) }
            oldTypes += [VorgaengerNutzerdaten.WatchProgress.self, VorgaengerNutzerdaten.FavoriteChannel.self]
            let oldSchema = Schema(oldTypes)
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("synced", schema: oldSchema, url: syncedURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(VorgaengerNutzerdaten.WatchProgress(
                streamID: "42", sourceID: source, kindRawValue: "vod", position: 600
            ))
            context.insert(VorgaengerNutzerdaten.FavoriteChannel(
                channelStreamID: "42", sourceID: source, kindRawValue: "vod"
            ))
            try context.save()
        }
        do {
            let titleChoice = ObjectIdentifier(TitleVersionChoice.self)
            let oldSchema = Schema(ModelContainerFactory.localTypes.filter { ObjectIdentifier($0) != titleChoice })
            let container = try ModelContainer(
                for: oldSchema,
                configurations: ModelConfiguration("local", schema: oldSchema, url: localURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "42", name: "Bestand"))
            try context.save()
        }

    }

    /// Die neuen Felder sind optional und tragen keinen `@Attribute(.unique)` (Regeln 4 und 5 der
    /// Projektarchitektur): Die Fassungswahl ist lokal und nie synchronisiert.
    @Test func dieFassungswahlIstLokalAngehaengtUndNieSynchronisiert() {
        let id = ObjectIdentifier(TitleVersionChoice.self)
        // B-905 Stufe 2 hängt die Kennungsliste dahinter; die Stelle der Fassungswahl bleibt die
        // vorletzte, und beide Typen stehen in genau dieser Reihenfolge am Ende.
        let types = ModelContainerFactory.localTypes
        #expect(types.dropLast().last.map { ObjectIdentifier($0) } == id)
        #expect(types.last.map { ObjectIdentifier($0) } == ObjectIdentifier(CachedEPGChannelList.self))
        #expect(!ModelContainerFactory.syncedTypes.contains { ObjectIdentifier($0) == id })
        #expect(!ModelContainerFactory.syncedSchema.entities.contains { $0.name == "TitleVersionChoice" })
        #expect(AppResetLocalCoverage.catalogTypes.contains(id))
        #expect(!AppResetLocalCoverage.downloadTypes.contains(id))
        let winSynced = ModelContainerFactory.syncedSchema.entities
        for name in ["WatchProgress", "FavoriteChannel"] {
            let entity = winSynced.first { $0.name == name }
            #expect(entity?.uniquenessConstraints.isEmpty == true)
        }
    }

    /// Quellenlöschung räumt die Fassungswahl der Quelle, nur ihre.
    @Test func quellenLoeschungRaeumtDieFassungswahlDerQuelle() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let gone = UUID(), kept = UUID()
        let context = ModelContext(container)
        for source in [gone, kept] {
            let row = Source(kind: .m3uURL, displayName: "S")
            row.id = source
            context.insert(row)
            context.insert(TitleVersionChoice(sourceID: source, kind: .vod, titleKey: "t:1", anchorStreamID: "1"))
        }
        try context.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        try await repository.removeAll(sourceID: gone)
        let remaining = try ModelContext(container).fetch(FetchDescriptor<TitleVersionChoice>())
        #expect(remaining.map(\.sourceID) == [kept])
    }
}
