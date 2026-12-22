import Foundation

/// **Ein Bestand in der Lesereihenfolge einer Playlist** (B-905, Plan §4.2).
///
/// Bestand heißt: die Sendungen, Sendernamen und Logos unter einer Kennung (`CachedProgramme.sourceID`
/// und Geschwister) — die eigene Playlist oder eine externe EPG-Quelle. Die Zugriffsart legt fest, welche
/// Zeilen der Bestand zeigt.
public struct EPGReadStore: Sendable, Hashable {
    public enum Access: Sendable, Hashable {
        /// **Der eigene Bestand der aktiven Playlist über den unveränderten heutigen Pfad** (Plan §4.2
        /// Regel 1): ohne Marker die generationslosen Zeilen samt Altpool, mit Marker dessen Generation.
        case ownLegacy(generation: UUID?)
        /// **Ein zusätzlicher Bestand, streng gelesen** (Plan §4.2 Regel 4): nur Zeilen genau dieser
        /// Kennung und dieser Generation, nie der Altpool. Ohne Marker gibt es diese Form nicht.
        case strict(generation: UUID)
    }

    public let storeID: UUID
    public let access: Access

    public init(storeID: UUID, access: Access) {
        self.storeID = storeID
        self.access = access
    }

    /// Der Marker, gegen den gelesen wurde (`nil` nur beim eigenen Bestand ohne Umschwenk).
    public var generation: UUID? {
        switch access {
        case .ownLegacy(let generation): generation
        case .strict(let generation): generation
        }
    }
}

/// **Die Lesefassung** (B-905, Plan §4.3): die geordnete Liste aus Bestand und Marker, gegen die eine
/// Lesung gelaufen ist.
///
/// Sie entsteht vor jeder Lesung und wird danach erneut erhoben; weicht sie ab, wird wiederholt. Jede
/// Lese-API gibt sie mit zurück. Wer Antworten merkt, bindet sie an diese Fassung: Eine andere Fassung
/// heißt, dass sich Reihenfolge, Auswahl oder Inhalt eines Bestands geändert haben kann.
///
/// Mit geschlossenem Freigabeschalter (`EPGSourcesReleaseGate`) enthält sie genau den eigenen Bestand
/// mit seinem Marker — sie ändert sich also genau dann, wenn sich heute die Generation ändert.
public struct EPGReadVersion: Sendable, Hashable {
    public let stores: [EPGReadStore]

    public init(stores: [EPGReadStore]) {
        self.stores = stores
    }
}
