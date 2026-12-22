import Foundation
import SwiftData
import IPTVEPG
import IPTVModels

/// Fehler der Rasterabfrage, die der Aufrufer selbst verursacht (B-878 B2).
public enum ProgrammeWindowError: Error, Equatable, Sendable {
    /// Mehr Sender in einem Aufruf als `EPGGridLayout.maxLookupsPerRead`.
    case tooManyLookups(limit: Int, requested: Int)
}

/// Der Sender, auf den die Auflösung eines Lookups in `programmes(...)` gefallen ist (B-878 B2).
///
/// **Undurchsichtig mit Absicht:** Wer die Beschreibung einer Sendung nachlädt, muss genau diesen
/// Sender lesen. Eine zweite Auflösung mit anderem Trefferkriterium (Sendung vorhanden statt
/// Laufendes zuerst) könnte auf einen anderen Sender fallen und dessen Text liefern.
///
/// Trägt auch den EPG-Zeitversatz des Lookups (B-893 PR 2): Die Sendung, die die Oberfläche
/// antippt, steht in ANGEZEIGTER Zeit; gespeichert ist sie um den Versatz früher.
///
/// **Und den Bestand (B-905, Plan §4.3):** Die Beschreibung kommt aus derselben Quelle wie die
/// Sendungen der Spur, nicht aus einer neuen Auflösung über die Lesereihenfolge.
public struct ResolvedChannel: Sendable, Hashable {
    let tvgID: String
    let shiftSeconds: Int
    let store: EPGReadStore
}

/// Die Beschreibung einer Sendung samt der Lesefassung, unter der sie gelesen wurde (B-905 PR 3).
public struct ProgrammeDescriptionRead: Sendable, Equatable {
    /// `nil`: keine Beschreibung, Sendung verschwunden oder Bestand nicht (mehr) in der Fassung.
    public let description: String?
    public let version: EPGReadVersion

    /// Für Leser-Attrappen der Verbraucher (B-905 PR 5d): Die Lesung selbst entsteht nur in `programmeDescriptionRead`.
    public init(description: String?, version: EPGReadVersion) {
        self.description = description
        self.version = version
    }
}

/// Ergebnis einer Rasterabfrage: Generation, Spuren und je Lookup der aufgelöste Sender.
public struct ProgrammeWindowRead: Sendable {
    /// Der Marker des eigenen Bestands der Playlist (wie bisher). Ändert sich bei geschlossenem
    /// Freigabeschalter genau dann, wenn sich `version` ändert.
    public let generation: UUID?
    public let lanes: [LiveProgrammeLayout.ChannelLookup: [GridProgramme]]
    /// Nur Lookups, die auf einen Sender aufgelöst wurden (sonst leere Spur ohne Eintrag).
    public let channels: [LiveProgrammeLayout.ChannelLookup: ResolvedChannel]
    /// Die Lesefassung, gegen die das ganze Raster gelesen wurde (B-905 PR 3).
    public let version: EPGReadVersion

    /// Für Leser-Attrappen der Verbraucher (B-905 PR 5d): Die Lesung selbst entsteht nur in `programmes(...)`.
    public init(
        generation: UUID?, lanes: [LiveProgrammeLayout.ChannelLookup: [GridProgramme]],
        channels: [LiveProgrammeLayout.ChannelLookup: ResolvedChannel], version: EPGReadVersion
    ) {
        self.generation = generation
        self.lanes = lanes
        self.channels = channels
        self.version = version
    }
}

/// Schlüssel des Zwischenspeichers der Rasterlesung: Kennung und Versatz.
private struct WindowMemoKey: Hashable {
    let id: String
    let shiftSeconds: Int
}

extension ProgrammeStore {
    public typealias ChannelLookup = LiveProgrammeLayout.ChannelLookup

    /// Sendungen mehrerer Sender für ein Zeitfenster — die Lesestelle des EPG-Rasters (B-878).
    ///
    /// - **Eine konsistente Lesung** über den ganzen Aufruf (`readScoped`); die zugrunde
    ///   liegende Generation und die Lesefassung kommen mit zurück, damit der Speicher der
    ///   Oberfläche eine stille Erneuerung ohne Zusatzabfrage erkennt.
    /// - **Höchstens 32 verschiedene Sender** je Aufruf (`EPGGridLayout.maxLookupsPerRead`), sonst
    ///   wirft der Aufruf `ProgrammeWindowError.tooManyLookups` — der Deckel ist eine Vorgabe an
    ///   den Aufrufer, keine stille Kürzung.
    /// - **Je Sender höchstens `EPGGridLayout.fetchLimit(for:)` Zeilen** (36 h: 440).
    /// - **Dieselbe Zuordnung wie Now/Next** (`firstHit`): Eine Kennung, die für `now` etwas
    ///   Laufendes oder Kommendes liefert, gewinnt; erst wenn kein Kandidat ein Laufendes oder
    ///   Kommendes hat, zählt der erste Kandidat mit Sendungen im Fenster (ein Sender, dessen
    ///   Programm vor Kurzem endete, zeigt dann wenigstens die Vergangenheit).
    /// - **Lesereihenfolge (B-905, Plan §4.3):** Phase 1 wählt den Bestand genau wie Jetzt/Gleich
    ///   (erster Bestand mit Daten nach E2, sonst der erste mit Laufendem oder Kommendem); Phase 2
    ///   den ersten Bestand mit Sendungen im Fenster. Ein Sender zeigt über das ganze Fenster genau
    ///   eine Quelle — kein Mischen einzelner Sendungen.
    /// - Ein Sender ohne Treffer erscheint mit leerer Liste; jeder angefragte Sender ist im
    ///   Ergebnis enthalten. Lesefehler werden **geworfen**, nicht verschluckt.
    ///
    /// `desc` ist nicht Teil des Ergebnisses (`programmeDescription`).
    public func programmes(
        lookups: [ChannelLookup], sourceID: UUID, window: Range<Date>, resolvingAt now: Date = .now
    ) throws -> ProgrammeWindowRead {
        let distinct = Set(lookups)
        guard distinct.count <= EPGGridLayout.maxLookupsPerRead else {
            throw ProgrammeWindowError.tooManyLookups(
                limit: EPGGridLayout.maxLookupsPerRead, requested: distinct.count
            )
        }
        let limit = EPGGridLayout.fetchLimit(for: window)

        // `readScoped` kann den Block wiederholen — Zustand daher INNEN anlegen.
        let read = try readScoped(playlist: sourceID) { snapshot in
            let stores = snapshot.version.stores
            // Der Seitenzustand entsteht je Leseversuch neu; mit einem Bestand ist er inaktiv.
            let context = GridPageContext(
                stores: stores, window: window, now: now, page: ReadPageState(snapshot: snapshot, lookups: distinct)
            )
            var readers = stores.map {
                ShiftedWindowReader(context: modelContext, store: $0, window: window, limit: limit)
            }
            var lanes: [ChannelLookup: [GridProgramme]] = [:]
            var channels: [ChannelLookup: ResolvedChannel] = [:]
            for lookup in distinct {
                try Task.checkCancellation()
                let lane = try resolveLane(lookup, in: context, readers: &readers)
                lanes[lookup] = lane.rows
                channels[lookup] = lane.channel
                readQueryCount += lane.queries
                try betweenPageLookupsForTesting?()
            }
            return (lanes: lanes, channels: channels)
        }
        return ProgrammeWindowRead(
            generation: read.snapshot.ownGeneration, lanes: read.result.lanes,
            channels: read.result.channels, version: read.snapshot.version
        )
    }

    /// Was alle Spuren einer Seite teilen: Bestände, Fenster, Zeitpunkt und Seitenzustand.
    private struct GridPageContext {
        let stores: [EPGReadStore]
        let window: Range<Date>
        let now: Date
        let page: ReadPageState
    }

    /// Das Ergebnis einer Spur: Zeilen, aufgelöster Sender und die Fensterabfragen der Leser.
    private struct LaneRead {
        let rows: [GridProgramme]
        let channel: ResolvedChannel?
        let queries: Int
    }

    /// Eine Spur: Phase 1 (Laufendes oder Kommendes, Bestand wie Jetzt/Gleich), sonst Phase 2 (erster
    /// Bestand mit Sendungen im Fenster), sonst leer.
    ///
    /// **Vorprobe (Plan §4.3 Nr. 4):** Bei mehr als einem Bestand gilt für die Spur eine Vorprobe mit der
    /// Grenze „der frühere Wert aus gespeichertem Jetzt und gespeichertem Fensterbeginn". In Phase 1
    /// fragt sie nur die zusätzlichen Bestände, in Phase 2 jeden. Sie gilt für diese eine Spur.
    private func resolveLane(
        _ lookup: ChannelLookup, in context: GridPageContext, readers: inout [ShiftedWindowReader]
    ) throws -> LaneRead {
        let (stores, window, now, page) = (context.stores, context.window, context.now, context.page)
        // Lebensdauer des Fenster-Memos nach dem SCHALTER, nicht nach der Bestandszahl:
        // Offen gilt es nur je Spur — eine Umbenennung ohne Markerwechsel darf einen leeren Treffer nicht
        // für die nächste Spur fortschreiben, auch mit genau einem Bestand. Geschlossen bleibt es
        // seitenweit (Abfragegleichheit mit `release/2.0`). Die Bestandszahl steuert nur Vorprobe und Namen.
        if readScopeGateIsOpen { for index in readers.indices { readers[index].clearMemo() } }
        let before = readers.reduce(0) { $0 + $1.queries }
        func spent() -> Int { readers.reduce(0) { $0 + $1.queries } - before }
        let shift = lookup.shiftSeconds
        let offset = TimeInterval(shift)
        let probe = page.isMultiStore
            ? SenderProbe(boundary: min(now, window.lowerBound).addingTimeInterval(-offset)) : nil
        if let current = try currentChoice(lookup, in: context, probe: probe) {
            let rows = try readers[current.index].rows(for: current.id, shiftSeconds: shift)
            let channel = ResolvedChannel(tvgID: current.id, shiftSeconds: shift, store: stores[current.index])
            return LaneRead(rows: rows, channel: channel, queries: spent())
        }
        // Phase 2: nichts Laufendes/Kommendes — erster Bestand mit Sendungen im Fenster.
        for (index, store) in stores.enumerated() {
            let past = try firstHit(
                tvgID: lookup.queryTVGID ?? "", channelNames: lookup.channelNames, store: store,
                chain: ChainState(page: page, probe: probe)
            ) { id -> [GridProgramme]? in
                let found = try readers[index].rows(for: id, shiftSeconds: shift)
                return found.isEmpty ? nil : found
            }
            if let past {
                let channel = ResolvedChannel(tvgID: past.id, shiftSeconds: shift, store: store)
                return LaneRead(rows: past.payload, channel: channel, queries: spent())
            }
        }
        return LaneRead(rows: [], channel: nil, queries: spent())
    }

    /// Phase 1 — genau das Kriterium von `nowNext`: der erste Bestand, der nach E2 Daten hat; sonst
    /// der erste mit Laufendem oder Kommendem. Je Bestand die unveränderte Kette aus `firstHit`.
    private func currentChoice(
        _ lookup: ChannelLookup, in context: GridPageContext, probe: SenderProbe?
    ) throws -> (index: Int, id: String)? {
        let (stores, now, page) = (context.stores, context.now, context.page)
        let storedNow = now.addingTimeInterval(-TimeInterval(lookup.shiftSeconds))
        var fallback: (index: Int, id: String)?
        for (index, store) in stores.enumerated() {
            let found = try firstHit(
                tvgID: lookup.queryTVGID ?? "", channelNames: lookup.channelNames, store: store,
                chain: ChainState(page: page, probe: store.isAdditional ? probe : nil),
                attempt: { id -> Date? in try firstCurrentStart(tvgID: id, store: store, at: storedNow) }
            )
            guard let hit = found else { continue }
            // E2 in gespeicherter Zeit: Die früheste Sendung mit `stop > jetzt` läuft schon oder
            // beginnt innerhalb des Horizonts — dieselbe Aussage wie `hasData` über Jetzt/Gleich.
            if hit.payload < storedNow.addingTimeInterval(Self.hasDataHorizon) { return (index, hit.id) }
            if fallback == nil { fallback = (index, hit.id) }
        }
        return fallback
    }

    /// Liest die Zeilen einer Kennung im ANGEZEIGTEN Fenster (B-893 PR 2). Angezeigtes Fenster −
    /// Versatz = gespeichertes Fenster; die Zeilen kommen anschließend um den Versatz verschoben
    /// zurück. Der Zwischenspeicher schlüsselt nach Kennung UND Versatz: Zwei Sender mit derselben
    /// Kennung und verschiedenem Versatz fragen ein anderes Fenster und liefern andere Zeiten.
    /// Ein Leser je Bestand (B-905): Der Zwischenspeicher gilt nur für diesen Bestand.
    private struct ShiftedWindowReader {
        let context: ModelContext
        let store: EPGReadStore
        let window: Range<Date>
        let limit: Int
        private var memo: [WindowMemoKey: [GridProgramme]] = [:]
        /// Abfragen dieses Lesers (für `readQueryCount`).
        private(set) var queries = 0

        init(context: ModelContext, store: EPGReadStore, window: Range<Date>, limit: Int) {
            self.context = context
            self.store = store
            self.window = window
            self.limit = limit
        }

        mutating func clearMemo() { memo = [:] }

        mutating func rows(for id: String, shiftSeconds: Int) throws -> [GridProgramme] {
            let key = WindowMemoKey(id: id, shiftSeconds: shiftSeconds)
            if let cached = memo[key] { return cached }
            let offset = TimeInterval(shiftSeconds)
            let stored = window.lowerBound.addingTimeInterval(-offset)
                ..< window.upperBound.addingTimeInterval(-offset)
            queries += 1
            let fetched = try context.fetch(ProgrammeFetch.window(
                tvgID: id, store: store, in: stored, limit: limit
            )).map {
                GridProgramme(title: $0.title, start: $0.start, stop: $0.stop).shifted(bySeconds: shiftSeconds)
            }
            memo[key] = fetched
            return fetched
        }
    }

    /// **Hat die Quelle überhaupt Programmdaten?** — das Signal auf Quellenebene, an dem die
    /// Oberfläche festmacht, ob sie das Raster anbietet (B-878 C).
    ///
    /// Bewusst nicht aus den gerade geladenen Sendern abgeleitet: Geladen wird nur, was sichtbar ist.
    /// Eine einzige gedeckelte Abfrage über den Index `[sourceID, generation]` je Bestand, innerhalb
    /// einer konsistenten Lesung und mit derselben Sichtbarkeitsregel wie jede Lesung (eine verwaiste
    /// Generation zählt nicht). Altzeilen ohne `sourceID` zählen hier nicht — es gibt sie nur aus
    /// der Zeit vor dem Feld, und jeder Import seither schreibt die Quelle mit.
    public func hasVisibleProgrammes(sourceID: UUID) throws -> Bool {
        try programmePresence(sourceID: sourceID).hasProgrammes
    }

    /// Wie `hasVisibleProgrammes`, samt Lesefassung (B-905 PR 3): wahr, sobald irgendein Bestand der
    /// Lesereihenfolge sichtbare Sendungen hat.
    public func programmePresence(sourceID: UUID) throws -> ProgrammePresenceRead {
        let read = try readScoped(playlist: sourceID) { snapshot in
            for store in snapshot.version.stores {
                var descriptor = ProgrammeFetch.allVisible(store: store)
                descriptor.fetchLimit = 1
                readQueryCount += 1
                if try !modelContext.fetch(descriptor).isEmpty { return true }
            }
            return false
        }
        return ProgrammePresenceRead(hasProgrammes: read.result, version: read.snapshot.version)
    }

    /// Beginn der frühesten Sendung mit `stop > now` — `nil`, wenn es nichts Laufendes oder
    /// Kommendes gibt. Dieselbe Abfrage wie bisher (Grenze 1); der Beginn trägt zusätzlich E2.
    private func firstCurrentStart(tvgID: String, store: EPGReadStore, at now: Date) throws -> Date? {
        readQueryCount += 1
        return try modelContext.fetch(ProgrammeFetch.nowNext(
            tvgID: tvgID, store: store, at: now, limit: 1
        )).first?.start
    }

    /// Die Beschreibung **einer** Sendung — beim Antippen nachgeladen, nicht Teil der Rasterabfrage.
    ///
    /// Gelesen wird **genau der Sender**, auf den `programmes(...)` aufgelöst hat (`channel`), im
    /// **Bestand dieser Spur** — es gibt keine zweite Auflösung und keinen Rückfall auf einen anderen
    /// Sender oder Bestand. Die Sendung wird über Beginn, Ende und Titel in der aktuellen Generation
    /// dieses Bestands gefunden. `nil`, wenn sie keine Beschreibung hat, inzwischen (Import)
    /// verschwunden ist, der Bestand keinen Marker mehr hat **oder nicht mehr zur Lesefassung der
    /// Playlist gehört** (Quelle abgeschaltet, ausgeblendet). `sourceID` ist die Playlist der Spur.
    public func programmeDescription(
        channel: ResolvedChannel, programme: GridProgramme, sourceID: UUID
    ) throws -> String? {
        try programmeDescriptionRead(channel: channel, programme: programme, sourceID: sourceID).description
    }

    /// **Die Beschreibung samt Lesefassung** (B-905 PR 3): Die Textabfrage läuft unter der
    /// Lesefassung der Playlist (`readScoped`, vor und nach der Abfrage erhoben). Der gespeicherte Bestand
    /// des `ResolvedChannel` muss in dieser Fassung stehen; gelesen wird mit der Zugriffsart und dem Marker
    /// der **Fassung**, nicht mit dem Wert, den die Spur einmal gespeichert hat. Eine Fassung, die den
    /// Bestand nicht (mehr) enthält, ergibt keinen Text. Geschlossen ist die Fassung der eigene Bestand:
    /// zwei Markerabfragen und eine Textabfrage wie bisher.
    public func programmeDescriptionRead(
        channel: ResolvedChannel, programme: GridProgramme, sourceID: UUID
    ) throws -> ProgrammeDescriptionRead {
        // Die Sendung kommt in angezeigter Zeit an; gespeichert ist sie um den Versatz früher.
        let stored = programme.shifted(bySeconds: -channel.shiftSeconds)
        let storeID = channel.store.storeID
        let read = try readScoped(playlist: sourceID) { snapshot -> String? in
            guard let store = snapshot.version.stores.first(where: { $0.storeID == storeID }) else { return nil }
            // Streng heißt: nie ohne Marker, also nie Altpool oder generationslose Zeilen.
            if case .strict = store.access, store.generation == nil { return nil }
            readQueryCount += 1
            let rows = try modelContext.fetch(ProgrammeFetch.candidates(
                tvgID: channel.tvgID, store: store, start: stored.start, stop: stored.stop
            ))
            let row = rows.first {
                $0.start == stored.start && $0.stop == stored.stop && $0.title == stored.title
            }
            return ProgrammeFetch.normalizedDescription(row?.desc)
        }
        return ProgrammeDescriptionRead(description: read.result, version: read.snapshot.version)
    }
}
