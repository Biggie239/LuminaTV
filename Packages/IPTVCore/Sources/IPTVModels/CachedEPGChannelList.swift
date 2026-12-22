import Foundation
import SwiftData

/// **Die Kennungsliste eines Programmführer-Bestands** (B-905 Stufe 2, Plan §21).
///
/// Eine Zeile je Bestand und Generation. Der Import schreibt sie im selben Schreibblock wie die
/// Sendungen (Phase ②), unter der Staging-Generation, und ändert sie danach nie. `entries` hält je
/// Senderkennung, die in dieser Generation mindestens eine Sendung hat, 16 Byte: den Prüfwert der
/// Kennung und das späteste Sendungsende (Aufbau und Prüfung: `EPGChannelListCodec`, IPTVSync).
///
/// **Sie liefert nie Zeilen, nur ein bewiesenes „nein".** „Kann dieser Bestand eine Zeile dieser
/// Kennung mit Ende nach der Grenze haben?" — ein „nein" spart dem Leser die Punktabfrage, ein „ja"
/// beweist nichts. Deshalb ist die Liste immer eine **Obermenge** der geschriebenen Sendungen.
///
/// **Gültig ist sie erst mit der Listenmarke** (`CachedSourceMeta.programmeChannelListGeneration`).
/// Ohne Marke ist die Zeile unsichtbar und bedeutet nichts.
///
/// **Rein lokal, nie über CloudKit** (Regel 3). Kein `@Attribute(.unique)` — gleiche Linie wie die
/// übrigen Cache-Tabellen. Keine optionalen Felder: Eine Zeile ohne Bestand oder Generation gäbe
/// es nicht, und `generation != G` kennt damit keine `NULL`-Falle.
@Model
public final class CachedEPGChannelList {
    public var sourceID: UUID = UUID()

    /// Dieselbe Generation wie die Sendungen desselben Umschwenks.
    public var generation: UUID = UUID()

    /// Fassung des Eintragsformats. Eine fremde Fassung heißt für den Leser „keine Liste".
    public var formatVersion: Int = 1

    /// Anzahl der Einträge; muss zur Länge von `entries` passen (16 Byte je Eintrag). 0 ist gültig:
    /// Ein leerer Bestand kostet den Leser dann nichts mehr.
    public var entryCount: Int = 0

    public var entries: Data = Data()

    /// Trägt die Punktabfrage `sourceID == S && generation == G` und zugleich alle Löschwege über das
    /// Präfix. Auf einer neuen, leeren Tabelle kostet er nichts.
    #Index<CachedEPGChannelList>([\.sourceID, \.generation])

    public init(sourceID: UUID, generation: UUID, formatVersion: Int, entryCount: Int, entries: Data) {
        self.sourceID = sourceID
        self.generation = generation
        self.formatVersion = formatVersion
        self.entryCount = entryCount
        self.entries = entries
    }
}
