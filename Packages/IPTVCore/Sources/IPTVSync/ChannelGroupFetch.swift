import Foundation
import SwiftData
import IPTVModels

/// Die **einzige** Stelle, an der Abfragen über `CachedChannelGroup` gebaut werden (B-612) —
/// Schwesterdatei zu `ChannelFetch`, nach demselben Muster und aus demselben Grund.
///
/// **Warum eine eigene Datei und kein Anbau an `ChannelFetch`:** Die Absicherung dieser Fläche ist
/// eine Konvention plus eine Greppr-Prüfung vor jedem PR, und die bleibt nur scharf, wenn sie je
/// Modell gilt: `FetchDescriptor<CachedChannelGroup>` und `#Predicate<CachedChannelGroup>` stehen
/// außerhalb der Tests ausschließlich hier. Läge alles in einer Datei, prüfte man nur noch, ob
/// irgendein Katalog-Modell irgendwo abgefragt wird — und genau die Unterscheidung ginge verloren.
///
/// **Ausgenommen sind die Löschwege** (`deleteExistingChannelGroups`): Sie bauen keinen
/// `FetchDescriptor`, sondern ein `delete(model:where:)`, und sie räumen bewusst über alle
/// Generationen hinweg. Ein Löschen, das nur die sichtbare Generation träfe, ließe genau die Reste
/// liegen, um die es hier geht.
enum ChannelGroupFetch {

    /// Die Gruppen-Zeilen EINER Quelle und EINES Kinds in der sichtbaren Generation.
    ///
    /// **Warum je Quelle und nicht über alle auf einmal (B-612):** Die Marker sind je Quelle und
    /// je Art verschieden, ein Prädikat kann aber nur EINEN Generationswert binden. Der frühere
    /// eine Fetch über alle Quellen mit anschließendem Swift-Filter ist damit nicht mehr möglich.
    /// Die Mehrkosten sind vernachlässigbar: Die Zahl der Quellen ist einstellig, und diese
    /// Tabelle hält eine Zeile je Gruppe statt je Kanal.
    static func ofSource(
        sourceID: UUID, kind: ChannelKind, generation: UUID?
    ) -> FetchDescriptor<CachedChannelGroup> {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate<CachedChannelGroup> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        )
        descriptor.includePendingChanges = false
        return descriptor
    }
}
