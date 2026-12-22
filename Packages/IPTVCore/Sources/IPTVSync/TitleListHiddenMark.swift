import Foundation
import SwiftData
import IPTVModels

/// **Der eine Schlüsselbauer der Ausblendungsmarke** (B-908 P6-1, Plan §30.b A, Befund O6). Eine Fläche, die
/// ausgeblendete Kategorien liest und danach über ein `await` hinweg wirkt, trägt die gelesene Menge als Marke und
/// vergleicht sie an der Wirkstelle mit der frisch gelesenen. Damit der Vergleich etwas aussagt, entstehen beide
/// Mengen **über diesen Bauer** — nie über eine zweite Schreibweise.
///
/// Die Marke umfasst **alle Arten** und ist **roh**: Der Gruppentitel wird nicht gefaltet (`""` bleibt `""`,
/// wie in `CatalogSearcher.hiddenGroupKeys` und in den Ausblende-Zeilen selbst). Ein Ausblendungsbuch und eine
/// Revision gibt es nicht (Plan Grundsatz 6): Die Marke ist die Menge selbst.
public enum TitleListHiddenMark {
    /// Die Schlüssel der Ausblende-Zeilen der genannten Quellen. Eine Zeile ohne Quelle zählt nicht.
    public static func mark(rows: [HiddenGroup], sourceIDs: Set<UUID>) -> Set<HiddenGroupKey> {
        Set(rows.compactMap { row in
            guard let sourceID = row.sourceID, sourceIDs.contains(sourceID) else { return nil }
            return HiddenGroupKey(sourceID: sourceID, kind: row.kind, groupTitle: row.groupTitle)
        })
    }

    /// Liest **alle** Ausblende-Zeilen (kleine Tabelle, ein Abruf) und filtert die Quellen in Swift — kein
    /// Array-`contains` im Prädikat. `includePendingChanges = false`: gelesen wird der gespeicherte Stand.
    public static func read(in context: ModelContext, sourceIDs: Set<UUID>) throws -> Set<HiddenGroupKey> {
        var descriptor = FetchDescriptor<HiddenGroup>()
        descriptor.includePendingChanges = false
        return mark(rows: try context.fetch(descriptor), sourceIDs: sourceIDs)
    }
}
