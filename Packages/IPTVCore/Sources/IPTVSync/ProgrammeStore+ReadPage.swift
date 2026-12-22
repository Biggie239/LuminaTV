import Foundation
import SwiftData
import IPTVEPG
import IPTVModels

/// **Der Seitenzustand einer Lesung** (B-905 PR 3, Plan §4.3 Leseweg Nr. 5 und 6).
///
/// Er wird INNERHALB der `readScoped`-Closure angelegt und gilt damit genau einen Leseversuch: Eine
/// Wiederholung (Umschwenk, Änderung der Lesefassung) beginnt mit leerem Zustand. Er hält nur die
/// Namenstabellen je Bestand — Kennungen aus der Namenstabelle ändern sich nur durch einen Umschwenk,
/// und der ändert die Lesefassung. **Die Vorprobe merkt er ausdrücklich nicht** (`SenderProbe`).
///
/// **Aktiv nur bei mehr als einem Bestand in der Lesefassung.** Mit einem Bestand gibt es weder
/// Vorprobe noch Namenstabelle; die Abfragefolge ist dann die von `release/2.0`. Ob der einzige
/// Bestand der eigene (mit Altpool) oder ein strenger externer ist, entscheidet allein seine
/// Zugriffsart (`EPGReadStore.access`), nie die Zahl der Bestände oder sein Index.
///
/// **Kennungslisten (B-905 Stufe 2, Plan §21.5 L2, L3):** Welche Bestände eine gültige Liste haben, sagt
/// der Schnappschuss des Versuchs (`EPGReadSnapshot.listedStores`) — Einzel-, Seiten- und Rasterlesung
/// legen den Zustand alle aus diesem einen Wert an. Geladen wird je Bestand beim ersten Bedarf und hier
/// gemerkt, auch das Ergebnis „keine Liste". Mit dem Zustand endet die Liste: Der Aktor hält keine.
final class ReadPageState {
    let isMultiStore: Bool
    /// Zusätzliche Bestände, deren Listenmarke laut Schnappschuss gleich ihrem Marker ist.
    let listedStores: Set<EPGReadStore>
    /// Alle Rückfallnamen der Seite, roh; die Namenstabelle fragt sie je Bestand in einer Abfrage.
    private let rawNames: [String]
    private var tables: [EPGReadStore: [String: String]] = [:]
    /// Geladene Listen je Bestand; `.some(nil)` heißt „geladen, aber keine Liste" (L4).
    private var channelLists: [EPGReadStore: EPGChannelList?] = [:]

    /// `usesChannelLists`: Nur Seitenlesung und Raster nutzen Kennungslisten. Die Einzellesung eines
    /// Senders (Player) legt den Zustand mit `false` an — dort lohnt die Ladung je Bestand nicht, und es
    /// gilt der Weg aus PR 3 mit der Vorprobe; die Listentabelle wird dann nie gelesen.
    init(snapshot: EPGReadSnapshot, channelNames: [String], usesChannelLists: Bool = true) {
        isMultiStore = snapshot.version.stores.count > 1
        listedStores = usesChannelLists ? snapshot.listedStores : []
        rawNames = channelNames
    }

    /// Eine Seite aus den Namen mehrerer Sender.
    convenience init(snapshot: EPGReadSnapshot, lookups: some Sequence<LiveProgrammeLayout.ChannelLookup>) {
        self.init(snapshot: snapshot, channelNames: lookups.flatMap(\.channelNames))
    }

    /// Die Kennungsliste eines gelisteten Bestands; beim ersten Bedarf geladen, danach gemerkt —
    /// einschließlich „keine Liste". Für einen nicht gelisteten Bestand `nil`, ohne zu laden.
    func channelList(
        of store: EPGReadStore, load: (EPGReadStore) throws -> EPGChannelList?
    ) rethrows -> EPGChannelList? {
        guard listedStores.contains(store) else { return nil }
        if let known = channelLists[store] { return known }
        let list = try load(store)
        channelLists[store] = .some(list)
        return list
    }

    /// Kanonischer Name → Kennung eines Bestands; beim ersten Bedarf geladen (eine Mengenabfrage auf
    /// die Namenstabelle), danach gemerkt.
    func nameTable(
        of store: EPGReadStore, load: ([String], EPGReadStore) throws -> [String: String]
    ) rethrows -> [String: String] {
        if let known = tables[store] { return known }
        let table = try load(rawNames, store)
        tables[store] = table
        return table
    }
}

/// **Die Vorprobe eines Senders** (B-905 PR 3, Plan §4.3 Leseweg Nr. 4).
///
/// Ein Wert je **Auflösungsdurchlauf eines Senders** über alle seine Bestände — nie über die Sender
/// einer Seite hinweg. Gemerkt wird je tatsächlich versuchter Kennung nur ihr ja oder nein, damit
/// dieselbe Kennung nicht für jeden zusätzlichen Bestand neu gefragt wird.
///
/// **Warum nicht über die Seite gemerkt wird:** `normalizeLegacyProgrammeIDs` schreibt Kennungen um,
/// ohne einen Marker zu ändern. Ein für die Seite gemerktes „nein" könnte einen später entstandenen
/// Treffer eines anderen Senders derselben Seite verschlucken. Innerhalb eines Durchlaufs liegen
/// zwischen erster und letzter Abfrage Millisekunden, und das Ergebnis entspricht dem Stand zum
/// Zeitpunkt der Vorprobe.
final class SenderProbe {
    /// Gespeicherte Zeit, ab der Zeilen zählen (Ende nach der Grenze).
    let boundary: Date
    private var known: [String: Bool] = [:]

    init(boundary: Date) {
        self.boundary = boundary
    }

    func result(for id: String) -> Bool? { known[id] }

    func remember(_ found: Bool, for id: String) { known[id] = found }
}

/// Was eine Auflösung kettenweit braucht: der Seitenzustand und — für zusätzliche Bestände — die Vorprobe
/// des Senders. `probe == nil` heißt: ohne Vorprobe fragen (eigener Bestand oder nur ein Bestand).
struct ChainState {
    let page: ReadPageState
    let probe: SenderProbe?
}

extension EPGReadStore {
    /// Ein zusätzlicher, streng gelesener Bestand — der eigene Bestand der Playlist ist `.ownLegacy`.
    var isAdditional: Bool {
        if case .strict = access { true } else { false }
    }
}

extension ProgrammeStore {
    /// **Gibt es irgendeine Zeile dieser Kennung mit Ende nach der Grenze?** (Vorprobe, eine Abfrage je
    /// Kennung und Durchlauf). Ein Datenbankfehler wirft: Er darf nie als „nein" und damit als leeres
    /// Ergebnis gelten.
    func probeFindsRows(for id: String, probe: SenderProbe) throws -> Bool {
        if let known = probe.result(for: id) { return known }
        readQueryCount += 1
        let found = try !modelContext.fetch(ProgrammeFetch.anyRow(tvgID: id, after: probe.boundary)).isEmpty
        probe.remember(found, for: id)
        return found
    }

    /// **Die Kennungsliste eines Bestands für diesen Leseversuch** (Plan §21.5 L3, L4) — höchstens eine
    /// Abfrage je gelistetem Bestand und Versuch. Die Abfrage nennt Bestand **und** Generation (C30).
    ///
    /// „Keine Liste" (`nil`) bei fehlender oder doppelter Zeile, fremder Formatfassung oder Daten, die
    /// der Leser nicht annimmt (Länge, Reihenfolge, Endzeiten) — nie „leer": Der Aufrufer fällt dann auf
    /// die Vorprobe zurück. Ein Datenbankfehler **wirft**; er darf nie als „nein" gelten.
    func channelList(of store: EPGReadStore, page: ReadPageState) throws -> EPGChannelList? {
        try page.channelList(of: store) { store in
            guard let generation = store.generation else { return nil }
            readQueryCount += 1
            let rows = try modelContext.fetch(
                ProgrammeFetch.channelList(sourceID: store.storeID, generation: generation)
            )
            guard rows.count == 1, let row = rows.first else { return nil }
            return EPGChannelList(formatVersion: row.formatVersion, entryCount: row.entryCount, entries: row.entries)
        }
    }

    /// Die Namenstabelle eines Bestands für die ganze Seite (höchstens eine Abfrage je Bestand).
    func nameTable(of store: EPGReadStore, page: ReadPageState) throws -> [String: String] {
        try page.nameTable(of: store) { names, store in try resolveNames(names, store: store) }
    }
}
