import Foundation
import SwiftData
import IPTVModels

extension ProgrammeFetch {
    // MARK: - Vorprobe und Namenstabelle (B-905 PR 3, Plan §4.3 Leseweg Nr. 4 und 5)

    /// **Die Vorprobe: Gibt es irgendeine Zeile genau dieser Kennung mit Ende nach der Grenze?**
    ///
    /// **Reine Negativliste.** Der Deskriptor trägt weder Quellen- noch Generationsfilter und keine
    /// Sortierung, der Deckel ist 1. Jedes Bestandsprädikat (eigener Bestand samt Altpool, strenger
    /// Bestand) ist eine Verschärfung von „diese Kennung, Ende nach der Grenze". Findet die Vorprobe
    /// nichts, findet jeder Bestand erst recht nichts; findet sie etwas, beweist das nichts — die Zeile
    /// kann zu einem fremden Bestand, dem Altpool oder einer verwaisten Generation gehören.
    ///
    /// Zeilen aus dieser Abfrage werden nie angezeigt; der Store macht daraus nur ja oder nein.
    /// Genau eine Kennung als Gleichheit: Das ist die einzige Form, die gemessen den Kennungsindex
    /// `[channelTvgID, stop]` nutzt (Mengenabfragen über Kennungen nicht, Plan §4.3).
    static func anyRow(tvgID: String, after boundary: Date) -> FetchDescriptor<CachedProgramme> {
        var descriptor = FetchDescriptor<CachedProgramme>(
            predicate: #Predicate<CachedProgramme> { $0.channelTvgID == tvgID && $0.stop > boundary }
        )
        descriptor.fetchLimit = 1
        return descriptor
    }

    /// **Die Listenzeile eines Bestands und einer Generation** (B-905 Stufe 2, Plan §21.2, §21.5).
    ///
    /// Eine Punktabfrage über den Index `[sourceID, generation]`; die Generation steht IM Prädikat,
    /// damit nie die Liste einer anderen Generation gelesen wird (C30). Deckel 2: Genau eine Zeile ist
    /// eine Liste, keine oder zwei heißen „keine Liste" (L4) — mehr zu holen kostet nur. Dieselbe
    /// Abfrage trägt die Nachbedingung der Marke im Umschwenk (W3).
    static func channelList(sourceID: UUID, generation: UUID) -> FetchDescriptor<CachedEPGChannelList> {
        var descriptor = FetchDescriptor<CachedEPGChannelList>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
        descriptor.fetchLimit = 2
        return descriptor
    }

    /// **Die Kennungen zu einer Menge kanonischer Sendernamen in einem Bestand** — die Sammelform von
    /// `channelTvgID(forChannelName:)` mit derselben Sichtbarkeitsregel; der Index
    /// `[sourceID, generation, displayName]` trägt sie. Die Eindeutigkeit prüft der Aufrufer je Name.
    /// Eine Mengenabfrage auf die Namenstabelle ist erlaubt (Plan §4.3 Nr. 1); auf Sendungen nie.
    static func channelNames(_ names: [String], store: EPGReadStore) -> FetchDescriptor<CachedEPGChannelName> {
        let sourceID = store.storeID
        guard let generation = store.generation else {
            return FetchDescriptor<CachedEPGChannelName>(predicate: #Predicate {
                $0.sourceID == sourceID && $0.generation == nil && names.contains($0.displayName)
            })
        }
        return FetchDescriptor<CachedEPGChannelName>(predicate: #Predicate {
            $0.sourceID == sourceID && $0.generation == generation && names.contains($0.displayName)
        })
    }
}
