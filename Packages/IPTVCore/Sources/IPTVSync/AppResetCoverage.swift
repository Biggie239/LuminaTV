import Foundation
import SwiftData
import IPTVModels

/// Eine Löschung, gebunden an ihren Typ. Die Liste ist die Ausführung — nicht ein Kommentar dazu.
struct AppResetDeleteOperation {
    let typeID: ObjectIdentifier
    let delete: (ModelContext, Int, Int, () throws -> Void) throws -> Void
    let remaining: (ModelContext) throws -> Int
}

enum AppResetSyncedCoverage {
    static func operations() -> [AppResetDeleteOperation] {
        [
            operation(HiddenGroup.self),
            operation(FavoriteGroup.self),
            operation(FavoriteChannel.self),
            operation(WatchProgress.self),
            operation(ChannelOverride.self),
            // B-905: Änderungszeilen der EPG-Quellen — objektweise, damit der Cloud-Reset sie auf allen
            // Geräten löscht (Plan §8 Nr. 15).
            operation(EPGSourceChange.self),
            operation(Source.self),
            operation(Profile.self)
        ]
    }

    static var deletionOrder: [ObjectIdentifier] { operations().map(\.typeID) }

    static func deleteAll(
        in context: ModelContext, pageSize: Int, maxPages: Int, save: () throws -> Void
    ) throws {
        for operation in operations() {
            try operation.delete(context, pageSize, maxPages, save)
        }
    }

    static func remainingCount(in context: ModelContext) throws -> Int {
        try operations().reduce(0) { try $0 + $1.remaining(context) }
    }

    private static func operation<T: PersistentModel>(
        _ type: T.Type
    ) -> AppResetDeleteOperation {
        AppResetDeleteOperation(
            typeID: ObjectIdentifier(type),
            delete: { context, pageSize, maxPages, save in
                try SyncedPagedDeletion.deleteAll(
                    type, in: context, pageSize: pageSize, maxPages: maxPages, save: save
                )
            },
            remaining: { context in
                try context.fetchCount(FetchDescriptor<T>())
            }
        )
    }
}

/// Die lokalen Tabellen, aufgeteilt in zwei benannte Partitionen (B-743).
///
/// **Warum die Aufteilung nötig ist.** Die Aufräum-Variante eines ferngesteuerten Resets löscht
/// den Katalog, lässt die Downloads aber stehen — eine Datei, die nur auf diesem Gerät liegt,
/// ist keine Folge des fremden Resets. `deleteAll` löscht beide Partitionen und bleibt der Weg
/// des eigenen und des vollen ferngesteuerten Laufs.
///
/// Ein Package-Test erzwingt: Vereinigung beider Partitionen ist genau `localTypes`, und sie
/// sind disjunkt. Wer eine Tabelle anlegt, ohne sie einzuordnen, fällt durch — dasselbe Muster
/// wie `ResetWriteCoverageTests`.
enum AppResetLocalCoverage {
    /// Katalog, Programmführer, Anreicherung, Gruppen — alles, was ein Import wieder herstellt.
    static func catalogOperations() -> [AppResetDeleteOperation] {
        // **Reihenfolge ist Schutz (B-908 A1):** Jede Operation wirkt sofort, ein Leser kann
        // dazwischen lesen. Erst die Marker (`CachedSourceMeta`) — danach ist alles Gestempelte
        // unsichtbar —, dann die Zeilen (Kanäle, Serien) und erst zuletzt die Gruppenzeilen, deren
        // Fehlen die Erwachsenen-Erkennung stumm offen ließe, solange noch Zeilen sichtbar sind.
        [
            bulk(CachedSourceMeta.self),
            bulk(CachedChannel.self),
            bulk(CachedSeries.self),
            bulk(CachedChannelGroup.self),
            bulk(CachedProgramme.self),
            bulk(CachedEnrichment.self),
            bulk(CachedSeasonEnrichment.self),
            bulk(CacheOwnershipMigrationState.self),
            bulk(CachedSeriesDerivation.self),
            bulk(CachedEPGChannelName.self),
            bulk(CachedSeriesEpisodeMemory.self),
            bulk(CachedProviderDetail.self),
            bulk(CachedTitleEnrichment.self),
            bulk(CachedSeasonTitleEnrichment.self),
            bulk(CachedSeriesEpisodeList.self),
            bulk(CachedTMDBTitle.self),
            bulk(CachedTMDBSeason.self),
            bulk(CachedMDBListRating.self),
            bulk(CachedEPGChannelIcon.self),
            bulk(CachedEpisodeSegments.self),
            bulk(TitleVersionChoice.self),
            // B-905 Stufe 2: Kennungsliste je Bestand — ein Rest verletzte „wie frisch installiert".
            bulk(CachedEPGChannelList.self)
        ]
    }

    /// Offline-Bestand. Nur der eigene und der volle ferngesteuerte Lauf fassen ihn an.
    static func downloadOperations() -> [AppResetDeleteOperation] {
        [
            bulk(OfflineDownload.self),
            bulk(DownloadAttempt.self),
            bulk(DownloadStorageMigrationState.self),
            bulk(DownloadAttemptAlias.self),
            bulk(DownloadedMedia.self)
        ]
    }

    static func operations() -> [AppResetDeleteOperation] {
        catalogOperations() + downloadOperations()
    }

    static var types: [ObjectIdentifier] { operations().map(\.typeID) }
    static var catalogTypes: [ObjectIdentifier] { catalogOperations().map(\.typeID) }
    static var downloadTypes: [ObjectIdentifier] { downloadOperations().map(\.typeID) }

    static func deleteAll(in context: ModelContext) throws {
        for operation in operations() {
            try operation.delete(context, 0, 0) {}
        }
    }

    /// Nur die Katalog-Partition — der Aufräum-Weg.
    static func deleteCatalog(in context: ModelContext) throws {
        for operation in catalogOperations() {
            try operation.delete(context, 0, 0) {}
        }
    }

    static func remainingCount(in context: ModelContext) throws -> Int {
        try operations().reduce(0) { try $0 + $1.remaining(context) }
    }

    /// Zählt nur die Katalog-Partition. Der gescopte Nachfege-Schritt darf die Downloads nicht
    /// mitzählen — sonst meldete er einen „Rest", den er gar nicht anfassen soll, und der Lauf
    /// scheiterte an seiner eigenen Nachbedingung.
    static func remainingCatalogCount(in context: ModelContext) throws -> Int {
        try catalogOperations().reduce(0) { try $0 + $1.remaining(context) }
    }

    private static func bulk<T: PersistentModel>(_ type: T.Type) -> AppResetDeleteOperation {
        AppResetDeleteOperation(
            typeID: ObjectIdentifier(type),
            delete: { context, _, _, _ in
                try context.delete(model: type)
            },
            remaining: { context in
                try context.fetchCount(FetchDescriptor<T>())
            }
        )
    }
}
