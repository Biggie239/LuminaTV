import Foundation
import SwiftData
import IPTVModels

/// Eine Seite wurde gelöscht und gespeichert, ohne dass der Bestand kleiner wurde.
/// Die Schleife bricht ab, statt sich zu drehen — ein Aktor, der nie zurückkehrt, ist
/// schlimmer als ein Fehler, den der Aufrufer sieht.
enum SyncedPagedDeletionError: Error, Equatable {
    case keinFortschritt(verbleibend: Int)
    /// Jede Seite hat Fortschritt gemacht, der Bestand ist aber nach der
    /// Obergrenze immer noch nicht leer — typisch für CloudKit-Nachlieferung.
    case seitenlimit(verbleibend: Int)
}

/// Objektweise, paginierte Löschung für synchronisierte Typen (B-728, B-729).
///
/// `delete(model:where:)` wirkt auf Store-Ebene und wird vom CloudKit-Spiegel nicht
/// exportiert. Deshalb holt diese Schleife eine Seite, löscht die Objekte einzeln
/// und speichert. Ohne Offset: nach `save()` sind die gelöschten Zeilen weg, der
/// nächste Fetch trifft den Rest.
///
/// **Gemessen wird an den eigenen Zeilen, nicht an einer Gesamtzahl.** Eine Gesamtzahl,
/// die nicht sinkt, ist kein Beweis für Stillstand: Ein zweites Gerät kann über CloudKit
/// genau währenddessen Zeilen nachliefern. Dann hätte ein Zähler das Löschen grundlos
/// scheitern lassen, obwohl die Seite korrekt weg war.
///
/// **Vorbedingung an den Kontext:** keine ungespeicherten Änderungen desselben Typs.
/// Die Seitenabfrage liest am Kontext vorbei (`includePendingChanges = false`), weil
/// sie sonst die eigenen, noch nicht gespeicherten Löschungen wieder einsammelte.
///
/// B-731 kann dieselbe Schleife mit einem `sourceID`-Prädikat wiederverwenden.
enum SyncedPagedDeletion {
    static let defaultMaxPages = 4_096

    static func deleteAll<T: PersistentModel>(
        _ type: T.Type,
        in context: ModelContext,
        pageSize: Int,
        maxPages: Int = defaultMaxPages,
        save: () throws -> Void
    ) throws {
        try delete(
            type,
            in: context,
            predicate: nil,
            page: Page(size: pageSize, maxPages: maxPages),
            save: save
        )
    }

    static func delete<T: PersistentModel>(
        _ type: T.Type,
        in context: ModelContext,
        matching predicate: Predicate<T>,
        pageSize: Int,
        maxPages: Int = defaultMaxPages,
        save: () throws -> Void
    ) throws {
        try delete(
            type,
            in: context,
            predicate: predicate,
            page: Page(size: pageSize, maxPages: maxPages),
            save: save
        )
    }

    private struct Page {
        let size: Int
        let maxPages: Int
    }

    private static func delete<T: PersistentModel>(
        _ type: T.Type,
        in context: ModelContext,
        predicate: Predicate<T>?,
        page: Page,
        save: () throws -> Void
    ) throws {
        var fetch = FetchDescriptor<T>()
        if let predicate {
            fetch.predicate = predicate
        }
        fetch.fetchLimit = page.size
        fetch.includePendingChanges = false
        var bereitsGeloescht = Set<PersistentIdentifier>()
        let limit = max(1, page.maxPages)
        var pages = 0

        while true {
            let rows = try context.fetch(fetch)
            guard !rows.isEmpty else { return }
            let offen = rows.filter { !bereitsGeloescht.contains($0.persistentModelID) }
            guard !offen.isEmpty else {
                throw SyncedPagedDeletionError.keinFortschritt(verbleibend: rows.count)
            }
            pages += 1
            if pages > limit {
                throw SyncedPagedDeletionError.seitenlimit(verbleibend: rows.count)
            }
            for row in offen {
                context.delete(row)
                bereitsGeloescht.insert(row.persistentModelID)
            }
            try save()
        }
    }
}
