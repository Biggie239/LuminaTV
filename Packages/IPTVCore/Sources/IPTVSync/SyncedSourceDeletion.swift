import Foundation
import SwiftData
import IPTVModels

/// Löscht eine Quelle **samt allem, was ihr gehört** — und zwar in dieser Reihenfolge.
///
/// Zu einer Quelle gehören vier synchronisierte Arten von Zeilen: ihre Ausblende-Regeln
/// (`HiddenGroup`, B-729), ihre Favoriten-Kategorien (`FavoriteGroup`, B-834), ihre Favoriten (`FavoriteChannel`) und ihre Weiterschauen-Fortschritte
/// (`WatchProgress`) — die beiden Letzteren seit B-731. Alle vier tragen die Quellen-Kennung als
/// einfaches Feld, nicht als SwiftData-Beziehung; niemand räumt sie also von allein weg.
///
/// **`ChannelOverride` steht bewusst NICHT in dieser Liste.** Der Typ ist zwar im
/// synchronisierten Schema registriert, hat aber gar kein Quellenfeld und wird von keinem
/// Produktionscode geschrieben oder gelesen. Er kann nicht verwaisen. Registriert bleibt er,
/// weil das synchronisierte Schema nur additiv wachsen darf (Regel 5).
///
/// Zwei Zusagen, die zusammengehören und deshalb hier zusammen wohnen:
///
/// 1. **Objektweise und paginiert.** `delete(model:where:)` wirkt auf Store-Ebene und wird vom
///    CloudKit-Spiegel nicht exportiert (B-729) — die anderen Geräte behielten die Zeilen einer
///    längst gelöschten Quelle. Ohne Offset: nach `save()` sind die gelöschten Zeilen weg, der
///    nächste Fetch trifft den Rest. Dass genau das passiert, prüft die Schleife selbst nach
///    (siehe `SyncedSourceDeletionError.keinFortschritt`) statt es anzunehmen.
/// 2. **Erst die Kinder, dann die Quelle.** Bricht eine Seite ab, bleibt die Quelle stehen und
///    ein zweiter Löschversuch räumt den Rest. Umgekehrt committete die erste Seite bereits die
///    Quellen-Löschung und hinterließe verwaiste Zeilen — genau den Zustand, den Zusage 1
///    beseitigen soll.
///
/// Die Reihenfolge liegt bewusst IN dieser Funktion und nicht bei ihrem Aufrufer: nur so kann ein
/// Test sie festnageln, indem er `save` scheitern lässt.
///
/// **Bewusst nur nach vorn (Nutzerentscheid 2026-08-18).** Zeilen, die vor B-731 verwaist sind,
/// bleiben liegen. Sie aufzuräumen hieße, sie an ihrer FEHLENDEN Quelle zu erkennen — und auf
/// einem frisch eingerichteten Gerät treffen Favoriten und Quellen nicht gleichzeitig ein. Eine
/// solche Aufräumung löschte dort echte Favoriten, und diese Löschung reiste auf alle Geräte.
/// Der Weg hängt deshalb am Löschvorgang, nie an einer Bestandsprüfung.
///
/// **Vorbedingung an den Kontext:** Er darf keine ungespeicherten Änderungen an diesen vier Typen
/// tragen. Die Seitenabfrage liest bewusst am Kontext vorbei (`includePendingChanges = false`),
/// weil sie sonst die eigenen, noch nicht gespeicherten Löschungen wieder einsammelte. Ein
/// ungespeicherter INSERT bliebe damit unsichtbar und würde vom abschließenden `save()`
/// gemeinsam mit der Quellen-Löschung festgeschrieben — genau die verwaiste Zeile, die hier
/// verhindert werden soll. `SourceRepository` erfüllt das (eigener Aktor-Kontext, schreibt nur
/// `Source`, speichert nach jedem Vorgang); ein künftiger Aufrufer muss es ebenfalls.
typealias SyncedSourceDeletionError = SyncedPagedDeletionError

enum SyncedSourceDeletion {
    static func delete(
        _ source: Source,
        in context: ModelContext,
        pageSize: Int,
        save: () throws -> Void
    ) throws {
        let sourceID = source.id
        try SyncedPagedDeletion.delete(
            HiddenGroup.self,
            in: context,
            matching: #Predicate { $0.sourceID == sourceID },
            pageSize: pageSize,
            save: save
        )
        try SyncedPagedDeletion.delete(
            FavoriteGroup.self,
            in: context,
            matching: #Predicate { $0.sourceID == sourceID },
            pageSize: pageSize,
            save: save
        )
        try SyncedPagedDeletion.delete(
            FavoriteChannel.self,
            in: context,
            matching: #Predicate { $0.sourceID == sourceID },
            pageSize: pageSize,
            save: save
        )
        try SyncedPagedDeletion.delete(
            WatchProgress.self,
            in: context,
            matching: #Predicate { $0.sourceID == sourceID },
            pageSize: pageSize,
            save: save
        )
        // B-905: Die Anbieter-Zeilen (Schalter, Intervall) dieser Playlist gehen objektweise mit. Andere
        // Änderungszeilen (eigene Quellen) gehören nicht zur Playlist und bleiben.
        let providerEnabled = EPGChangeKind.providerEnabled.rawValue
        let providerInterval = EPGChangeKind.providerInterval.rawValue
        try SyncedPagedDeletion.delete(
            EPGSourceChange.self,
            in: context,
            matching: #Predicate {
                $0.entryID == sourceID && ($0.kindRaw == providerEnabled || $0.kindRaw == providerInterval)
            },
            pageSize: pageSize,
            save: save
        )
        context.delete(source)
        try save()
    }
}
