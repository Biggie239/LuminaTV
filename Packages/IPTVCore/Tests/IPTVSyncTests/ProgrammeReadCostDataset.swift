import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Datenbanken der Paketmessung** (B-905 PR 3 und 3b, Plan §4.6, §21.8): ein eigener Bestand (D1),
/// sechs Bestände in der Lesereihenfolge plus ein siebter, abgeschalteter für Lage d (D6), und dasselbe
/// mit dreimal so vielen Sendern je Bestand (D6 groß). Nur Messaufbau, kein Produktionscode.
///
/// **Jeder Bestand trägt eine Kennungsliste** (Stufe 2). Sie entsteht über Sammler und Kodierer des
/// Produktionscodes (`EPGChannelListCollector`, `payload()`), gefüttert mit genau den Zeilen, die in den
/// Bestand geschrieben werden; nur die Listenmarke setzt die Naht (`ChannelListStoreEdits.setMark`).
/// Der Weg ohne Liste entsteht an derselben Datenbank über `setChannelListsEnabledForTesting(false)`.
struct ReadCostDataset {
    /// Lagen: a Treffer im eigenen Bestand · b in keinem · c erst im letzten · d nur im siebten Bestand
    /// außerhalb der Lesereihenfolge · e1/e2: Treffer im letzten Bestand, in den Zwischenbeständen nur
    /// abgelaufene Sendungen; e1 endet im letzten Bestand genau „jetzt", e2 genau am Fensterbeginn.
    enum Lage: String, CaseIterable { case a, b, c, d, e1, e2 }

    /// Fester Zeitpunkt der Lage e (Minuten zu `t0`): Das Raster der Messung reicht von −60 bis +120.
    static let windowStartMinutes = -60.0

    static let showsPerDay = 30
    static let days = 7
    static let pageSize = 64

    let fx: EPGReadOrderFixture
    /// Die Bestände der Lesereihenfolge, der eigene zuerst.
    let stores: [UUID]
    /// Der siebte Bestand (nur D6): hat Marker, ist aber abgeschaltet.
    let hidden: UUID?
    let channelCount: Int
    private(set) var rows = 0
    /// Die Marker-Generation je Bestand (auch des siebten).
    private(set) var generations: [UUID: UUID] = [:]
    /// Einträge und Bytes der Listenzeile je Bestand.
    private(set) var listShapes: [UUID: (entries: Int, bytes: Int)] = [:]

    /// Familien: `a` in allen Beständen der Lesereihenfolge, `c` im letzten, `d` im siebten; `b` nirgends.
    static func id(_ lage: Lage, _ index: Int) -> String { "\(lage.rawValue)\(String(format: "%04d", index))" }

    /// 64 Sender einer Lage: eine kanonische Kennung und ein Rückfallname, der in keiner Namenstabelle steht.
    func lookups(_ lage: Lage) throws -> [LiveProgrammeLayout.ChannelLookup] {
        try (0..<Self.pageSize).map { index in
            let id = Self.id(lage, index)
            return try fx.lookup(id, name: "Sender \(id)")
        }
    }

    /// **Lastfall (nur Bericht):** Rohkennung weicht von der kanonischen ab, und zwei Namen lösen in jedem
    /// Bestand auf Kennungen auf, die nur im siebten Bestand Zeilen haben (Vorprobe „ja", Punktabfragen leer).
    func heavyLookups() throws -> [LiveProgrammeLayout.ChannelLookup] {
        try (0..<Self.pageSize).map { index in
            try #require(LiveProgrammeLayout.channelLookup(
                tvgID: "X\(index)", name: "Anzeige \(index)", epgName: "Programm \(index)", shiftSeconds: 0
            ))
        }
    }

    // MARK: Aufbau (nicht Teil der Messung)

    static func build(channels: Int, stores storeCount: Int, withHidden: Bool) async throws -> ReadCostDataset {
        let fx = try EPGReadOrderFixture()
        var ids = [fx.playlist]
        for index in 0..<(storeCount - 1) { ids.append(try await fx.addSource(sortIndex: index)) }
        let hidden = withHidden ? try await fx.addSource(sortIndex: 9, enabled: false) : nil
        var dataset = ReadCostDataset(fx: fx, stores: ids, hidden: hidden, channelCount: channels)
        for (position, id) in (ids + (hidden.map { [$0] } ?? [])).enumerated() {
            let generation = UUID()
            var collector = EPGChannelListCollector()
            var families: [Lage] = []
            if position < ids.count { families.append(.a) }
            if storeCount > 1, position == ids.count - 1 { families.append(.c) }
            if let hidden, id == hidden { families.append(.d) }
            for family in families {
                dataset.rows += try dataset.insertFamily(family, storeID: id, generation: generation, collector: &collector)
            }
            if storeCount > 1, position >= 1, position < ids.count {
                dataset.rows += try dataset.insertBoundaryFamilies(
                    storeID: id, generation: generation, isLast: position == ids.count - 1, collector: &collector
                )
            }
            if let hidden, id == hidden {
                dataset.rows += try dataset.insertHeavyTargets(storeID: id, generation: generation, collector: &collector)
            }
            if position < ids.count { try dataset.insertHeavyNames(storeID: id, position: position, generation: generation) }
            try dataset.insertList(collector, storeID: id, generation: generation)
            try ReadOrderStoreEdits.setMarker(generation, of: id, in: fx.container)
            try ChannelListStoreEdits.setMark(generation, of: id, in: fx.container)
            dataset.generations[id] = generation
        }
        return dataset
    }

    /// Schreibt die Listenzeile aus dem Sammler — über den Kodierer des Produktionscodes.
    private mutating func insertList(_ collector: EPGChannelListCollector, storeID: UUID, generation: UUID) throws {
        let payload = try #require(collector.payload())
        let context = ModelContext(fx.container)
        context.insert(CachedEPGChannelList(
            sourceID: storeID, generation: generation, formatVersion: payload.formatVersion,
            entryCount: payload.entryCount, entries: payload.entries
        ))
        try context.save()
        listShapes[storeID] = (payload.entryCount, payload.entries.count)
    }

    /// Fügt eine Sendung ein und füttert den Sammler mit demselben geschriebenen Ende.
    private static func insert(_ row: CachedProgramme, into context: ModelContext, collector: inout EPGChannelListCollector) {
        context.insert(row)
        collector.note(row.channelTvgID, stop: row.stop)
    }

    /// Entzieht den Beständen die Listenmarke (Test-Naht): ohne Marke gilt für sie der Weg ohne Liste.
    func dropListMarks(of storeIDs: [UUID]) throws {
        for id in storeIDs { try ChannelListStoreEdits.setMark(nil, of: id, in: fx.container) }
    }

    /// Setzt die Listenmarken wieder auf den Marker (nach `dropListMarks`).
    func restoreListMarks(of storeIDs: [UUID]) throws {
        for id in storeIDs { try ChannelListStoreEdits.setMark(generations[id], of: id, in: fx.container) }
    }

    /// Sendungen und Namen einer Familie in einem Bestand. Eine Sendung dauert 48 Minuten; bei `t0` läuft
    /// genau eine je Kennung.
    private func insertFamily(
        _ lage: Lage, storeID: UUID, generation: UUID, collector: inout EPGChannelListCollector
    ) throws -> Int {
        let length = Double(24 * 60 / Self.showsPerDay)
        let total = Self.showsPerDay * Self.days
        let first = -length * Double(total / 2)
        var written = 0
        var context = ModelContext(fx.container)
        context.autosaveEnabled = false
        for channel in 0..<channelCount {
            let id = Self.id(lage, channel)
            context.insert(CachedEPGChannelName(
                displayName: "Sender \(id)", channelTvgID: id, sourceID: storeID, generation: generation
            ))
            for show in 0..<total {
                let from = first + length * Double(show)
                Self.insert(CachedProgramme(
                    channelTvgID: id, title: "Sendung \(show)",
                    start: EPGReadOrderFixture.at(from), stop: EPGReadOrderFixture.at(from + length),
                    sourceID: storeID, generation: generation
                ), into: context, collector: &collector)
                written += 1
            }
            if channel % 25 == 24 {
                try context.save()
                context = ModelContext(fx.container)
                context.autosaveEnabled = false
            }
        }
        try context.save()
        return written
    }

    /// Lage e (eine Seite Sender): In den Zwischenbeständen nur abgelaufene Sendungen (Ende −300 Minuten,
    /// vor dem Fensterbeginn); im letzten Bestand je Familie eine Sendung an der Grenze — e1 endet genau
    /// „jetzt" (0), e2 genau am Fensterbeginn (−60). Beides ist die strenge Grenze `stop > Grenze`.
    private func insertBoundaryFamilies(
        storeID: UUID, generation: UUID, isLast: Bool, collector: inout EPGChannelListCollector
    ) throws -> Int {
        let context = ModelContext(fx.container)
        var written = 0
        for (lage, end) in [(Lage.e1, 0.0), (Lage.e2, Self.windowStartMinutes)] {
            for index in 0..<Self.pageSize {
                let stop = isLast ? end : -300
                Self.insert(CachedProgramme(
                    channelTvgID: Self.id(lage, index), title: "Grenze",
                    start: EPGReadOrderFixture.at(stop - 48), stop: EPGReadOrderFixture.at(stop),
                    sourceID: storeID, generation: generation
                ), into: context, collector: &collector)
                written += 1
            }
        }
        try context.save()
        return written
    }

    /// Zeilen der Kennungen, auf die die Namen des Lastfalls auflösen — nur im siebten Bestand.
    private func insertHeavyTargets(
        storeID: UUID, generation: UUID, collector: inout EPGChannelListCollector
    ) throws -> Int {
        let context = ModelContext(fx.container)
        var written = 0
        for position in 0..<stores.count {
            for index in 0..<Self.pageSize {
                for letter in ["x", "y"] {
                    Self.insert(CachedProgramme(
                        channelTvgID: "m\(position)\(letter)\(index)", title: "Ziel",
                        start: EPGReadOrderFixture.at(-10), stop: EPGReadOrderFixture.at(50),
                        sourceID: storeID, generation: generation
                    ), into: context, collector: &collector)
                    written += 1
                }
            }
        }
        try context.save()
        return written
    }

    /// Namen des Lastfalls: in jedem Bestand der Lesereihenfolge eigene Zielkennungen.
    private func insertHeavyNames(storeID: UUID, position: Int, generation: UUID) throws {
        let context = ModelContext(fx.container)
        for index in 0..<Self.pageSize {
            context.insert(CachedEPGChannelName(
                displayName: "Programm \(index)", channelTvgID: "m\(position)x\(index)", sourceID: storeID, generation: generation
            ))
            context.insert(CachedEPGChannelName(
                displayName: "Anzeige \(index)", channelTvgID: "m\(position)y\(index)", sourceID: storeID, generation: generation
            ))
        }
        try context.save()
    }
}

/// Was die Einzelzeiten messen: ein strenger und ein eigener Bestand, ein Treffer, ein Fehltreffer und
/// die Namen einer Seite.
struct SingleTimingTargets {
    let strict: EPGReadStore
    let own: EPGReadStore
    let hitID: String
    let missID: String
    let names: [String]
}

extension ProgrammeStore {
    /// **Einzelzeiten** (Mittel in ms je Aufruf, B-905 PR 3): Vorprobe mit und ohne Treffer, strenger
    /// Treffer, eigener Treffer und die gefüllte Namenstabelle mit dem tatsächlichen Deskriptor (64 Namen,
    /// alle lösen auf). Läuft im Aktor; nur für die Messung.
    func measureSingles(_ targets: SingleTimingTargets, repetitions: Int) throws -> [(label: String, milliseconds: Double)] {
        let (strict, own, hitID, missID, names) = (targets.strict, targets.own, targets.hitID, targets.missID, targets.names)
        let now = EPGReadOrderFixture.t0
        func average(_ body: () throws -> Void) rethrows -> Double {
            let clock = ContinuousClock()
            let start = clock.now
            for _ in 0..<repetitions { try body() }
            let span = start.duration(to: clock.now)
            return (Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15) / Double(repetitions)
        }
        return [
            ("Vorprobe mit Treffer", try average { _ = try probeFindsRows(for: hitID, probe: SenderProbe(boundary: now)) }),
            ("Vorprobe ohne Treffer", try average { _ = try probeFindsRows(for: missID, probe: SenderProbe(boundary: now)) }),
            ("strenger Treffer (Jetzt/Gleich, Deckel 8)", try average { _ = try fetchNowNext(
                tvgID: hitID, store: strict, at: now, options: ReadOptions()
            ) }),
            ("eigener Treffer (Jetzt/Gleich, Deckel 8)", try average { _ = try fetchNowNext(
                tvgID: hitID, store: own, at: now, options: ReadOptions()
            ) }),
            ("Namenstabelle, 64 Namen aufgelöst", try average { _ = try resolveNames(names, store: strict) })
        ]
    }
}

extension ProgrammeStore {
    /// **Einzelzeit der Listenladung** (B-905 Stufe 2, Plan §21.8): zweimal hintereinander
    /// `channelList(of:page:)` mit je neuem Seitenzustand — der erste Aufruf im Kontext dieses Stores
    /// („frisch" bei einem neuen Store), der zweite „warm". Der Schnappschuss wird vor der Zeitnahme
    /// erhoben und nicht mitgemessen. `nil` heißt: Der Schnappschuss nennt keinen gelisteten Bestand oder
    /// die Liste wurde nicht angenommen.
    func measureListLoad(playlist: UUID) throws -> (first: Double, second: Double)? {
        let snapshot = try readSnapshot(playlist: playlist)
        guard let store = snapshot.listedStores.first else { return nil }
        func timed() throws -> Double? {
            let page = ReadPageState(snapshot: snapshot, channelNames: [])
            let clock = ContinuousClock()
            let start = clock.now
            let list = try channelList(of: store, page: page)
            let span = start.duration(to: clock.now)
            guard list != nil else { return nil }
            return Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
        }
        guard let first = try timed(), let second = try timed() else { return nil }
        return (first, second)
    }
}

/// Ein Bestand mit nur einer Liste von `entries` Kennungen (ohne Sendungen), erzeugt über Sammler und
/// Kodierer des Produktionscodes — für die Einzelzeiten der Listenladung.
struct ListLoadDataset {
    let fx: EPGReadOrderFixture
    let storeID: UUID
    let entries: Int
    let payload: EPGChannelListPayload

    static func build(entries: Int) async throws -> ListLoadDataset {
        let fx = try EPGReadOrderFixture()
        let storeID = try await fx.addSource(sortIndex: 0)
        var collector = EPGChannelListCollector()
        for index in 0..<entries {
            collector.note("kennung-\(index).tv", stop: EPGReadOrderFixture.at(Double(60 + index % 500)))
        }
        let payload = try #require(collector.payload())
        let generation = UUID()
        let context = ModelContext(fx.container)
        context.insert(CachedEPGChannelList(
            sourceID: storeID, generation: generation, formatVersion: payload.formatVersion,
            entryCount: payload.entryCount, entries: payload.entries
        ))
        try context.save()
        try ReadOrderStoreEdits.setMarker(generation, of: storeID, in: fx.container)
        try ChannelListStoreEdits.setMark(generation, of: storeID, in: fx.container)
        return ListLoadDataset(fx: fx, storeID: storeID, entries: entries, payload: payload)
    }
}
